// FOSSiBOT, SYDPOWER, AFERIY and ABOK stations (the BrightEMS / Sydpower "V0" platform).
//
// Ported from aogden24-byte/brightems_ble (custom_components/brightems_ble/protocol.py),
// MIT License, Copyright (c) 2026 aogden24-byte.
// Register meanings cross-checked against Ylianst/ESP-FBot (components/fbot/fbot.h, fbot.cpp;
// Apache-2.0; only facts were compared, no code was taken from it) and iamslan/ha-fossibot
// (docs/PROTOCOL_AUDIT.md, sydpower/registers.py, switch.py; MIT License, Copyright (c) 2025 iamslan).
//
// The protocol is plain Modbus RTU over BLE, no encryption and no pairing:
//
//     read     11 03|04 00 00 00 50 CRC          80 holding (settings) | input (live) registers
//     answer   11 03|04 00 00 00 50 <160 bytes> CRC   (unlike real Modbus, start and count are echoed)
//     write    11 06 RR RR VV VV CRC             echoed back unchanged
//     refused  11 83|84|86 EE CRC                Modbus exception
//
// The CRC is CRC-16/MODBUS sent HIGH byte first (Bluetti sends it low byte first).

import Foundation

public final class FossibotDriver: StationDriver {
    public static let brand = Brand.fossibot

    /// Advertised name prefixes, from brightems_ble's manifest. Most units advertise
    /// "POWER-XXXX" (last four hex digits of an internal id), which says nothing about
    /// the brand or model. VEVOR is left out on purpose: it names many unrelated products.
    static let namePrefixes = ["FOSSIBOT", "AFERIY", "FOSS_", "ABOK", "INDIEN", "SOLARPLAY"]

    public static func detect(_ ad: Advertisement) -> DetectedStation? {
        guard let raw = ad.name?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        let name = raw.uppercased()
        if name.hasPrefix("POWER-") {
            // Exactly four hex digits, so "POWER-BANK" and friends are not taken.
            let suffix = name.dropFirst("POWER-".count)
            guard suffix.count == 4, suffix.allSatisfy(\.isHexDigit) else { return nil }
            return DetectedStation(brand: .fossibot, model: raw, info: ["name": raw])
        }
        guard let maker = namePrefixes.first(where: { name.hasPrefix($0) }) else { return nil }
        // "FOSS_…" is the F1800, which uses the FFFF layout (untested upstream).
        let info = ["name": raw, "maker": maker == "FOSS_" ? "FOSSIBOT" : maker]
        return DetectedStation(brand: .fossibot, model: modelName(in: name) ?? raw, info: info)
    }

    /// Finds a marketing model ("F2400", "F3600 Pro", "N052", "P310", "Ark3600") in an
    /// upper-cased advertised name, if the name carries one at all.
    static func modelName(in name: String) -> String? {
        let tokens = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        for (i, token) in tokens.enumerated() {
            var core = token
            var pro = i + 1 < tokens.count && tokens[i + 1] == "PRO"
            if core.hasSuffix("PRO") && core.count > 3 {
                core.removeLast(3)
                pro = true
            }
            let digits = core.dropFirst()
            if let first = core.first, "FNP".contains(first), (3...4).contains(digits.count),
               digits.allSatisfy(\.isNumber) {
                return core + (pro ? " Pro" : "")
            }
            if core.hasPrefix("ARK"), core.count > 3, core.dropFirst(3).allSatisfy(\.isNumber) {
                return "Ark" + core.dropFirst(3)
            }
        }
        return nil
    }

    /// Rated battery capacity in Wh. The P310's registers (holding 40/41) give 3840 Wh,
    /// the rest are the makers' ratings.
    public static let capacities: [String: Double] = [
        "F2400": 2048, "F3600 Pro": 3840, "F1800": 1024,
        "N052": 2048, "N066": 3840,
        "P210": 2048, "P310": 3840,
    ]

    /// The first layout is used by AFERIY P210/P310, FOSSiBOT F2400/F3600 Pro and ABOK;
    /// the others were reported on newer or smaller models (brightems_ble GATT_LAYOUTS).
    public static let gatt: [GattLayout] = [
        GattLayout(service: "A002", notify: "C305", write: "C304"),
        GattLayout(service: "FFF0", notify: "FFF1", write: "FFF2"),
        GattLayout(service: "FFFF", notify: "FF02", write: "FF01"),
    ]

    // MARK: Registers

    static let address: UInt8 = 0x11
    static let readHolding: UInt8 = 0x03
    static let readInput: UInt8 = 0x04
    static let writeSingle: UInt8 = 0x06
    static let registerCount = 80

    /// Holding registers that switch outputs; 1 = on, 0 = off.
    static let usbRegister: UInt16 = 24
    static let dcRegister: UInt16 = 25
    static let acRegister: UInt16 = 26

    /// How long a request may go unanswered before the next one is sent.
    static let responseTimeout: TimeInterval = 5
    /// Unanswered reads on a fresh connection before we tell the user.
    static let maxMissedReads = 3

    // MARK: State

    private let station: DetectedStation
    private var assembler = FossibotFrameAssembler()
    /// Requests waiting to be sent. The station answers one request at a time, so
    /// writes and reads are queued and sent after the previous reply (or a timeout).
    private var queue: [[UInt8]] = []
    private var inFlight: (function: UInt8, sentAt: Date)?
    private var missedReads = 0
    private var gotData = false
    private var failed = false

    /// Last live data; switch states are kept apart so a write echo can update them.
    private var live: FossibotLiveData?
    private var acOn: Bool?
    private var dc12On: Bool?
    private var usbOn: Bool?

    public init(station: DetectedStation, secret: String?) throws {
        self.station = station
    }

    public func start(now: Date) throws -> [DriverEvent] {
        assembler = FossibotFrameAssembler()
        queue = [Self.readRequest(Self.readInput)]
        inFlight = nil
        return [.ready] + sendNext(now: now)
    }

    public func receive(_ data: [UInt8], now: Date) throws -> [DriverEvent] {
        var events: [DriverEvent] = []
        for frame in assembler.feed(data, now: now) {
            if let f = inFlight, f.function == frame.function {
                inFlight = nil
                missedReads = 0
            }
            switch frame.kind {
            case .registers(let function, let regs) where function == Self.readInput:
                let data = FossibotLiveData(regs)
                live = data
                acOn = data.acOn
                dc12On = data.dc12On
                usbOn = data.usbOn
                gotData = true
                events.append(.reading(reading(now: now)))
            case .write(let register, let value):
                // The echo means the station took the write; show it at once,
                // the next input read confirms it.
                switch register {
                case Self.acRegister: acOn = value == 1
                case Self.dcRegister: dc12On = value == 1
                case Self.usbRegister: usbOn = value == 1
                default: break
                }
                if live != nil { events.append(.reading(reading(now: now))) }
            case .registers, .exception:
                // Holding registers are not needed for the menu. A refused write
                // changes nothing; the next input read shows the real state.
                break
            }
        }
        if inFlight == nil { events += sendNext(now: now) }
        return events
    }

    public func poll(now: Date) -> [DriverEvent] {
        if let f = inFlight {
            if now.timeIntervalSince(f.sentAt) < Self.responseTimeout { return [] }
            inFlight = nil
            if f.function == Self.readInput {
                missedReads += 1
                if !gotData && missedReads >= Self.maxMissedReads && !failed {
                    failed = true
                    return [.failed("The station does not answer. Close the BrightEMS app (the station "
                                    + "takes one Bluetooth connection at a time) and try again. Newer models "
                                    + "such as the FOSSiBOT F7200 use another protocol and are not supported.")]
                }
            }
        }
        let read = Self.readRequest(Self.readInput)
        if !queue.contains(read) { queue.append(read) }
        return sendNext(now: now)
    }

    public func setOutput(_ output: Output, on: Bool, now: Date) throws -> [DriverEvent] {
        // Some firmware (seen on the F2400 by iamslan/ha-fossibot) treats any write to
        // these registers as a toggle, whatever the value. So write only the registers
        // whose known state differs from the target; with no reading yet, write anyway.
        let targets: [(UInt16, Bool?)] = output == .ac
            ? [(Self.acRegister, acOn)]
            // The menu's DC switch means "12 V and USB": the station has separate
            // switches for them, so both are set together.
            : [(Self.dcRegister, dc12On), (Self.usbRegister, usbOn)]
        let writes = targets.filter { $0.1 != on }.map { Self.writeRequest($0.0, value: on ? 1 : 0) }
        if writes.isEmpty { return [] }
        // A newer command for the same register replaces one still waiting.
        let registers = Set(writes.map { Array($0[2...3]) })
        queue.removeAll { frame in frame[1] == Self.writeSingle && registers.contains(Array(frame[2...3])) }
        queue += writes
        let read = Self.readRequest(Self.readInput)
        queue.removeAll { $0 == read }
        queue.append(read) // refresh right after the writes
        return inFlight == nil ? sendNext(now: now) : []
    }

    private func sendNext(now: Date) -> [DriverEvent] {
        guard inFlight == nil, !queue.isEmpty else { return [] }
        let frame = queue.removeFirst()
        inFlight = (frame[1], now)
        // ESP-FBot writes without response, and that works on real stations.
        return [.send(frame, withResponse: false)]
    }

    private func reading(now: Date) -> Reading {
        var r = Reading(model: station.model, updated: now, canSwitch: [.ac, .dc])
        r.brand = .fossibot
        r.acOn = acOn
        r.dcOn = dc12On.map { $0 || (usbOn ?? false) } ?? usbOn
        guard let d = live else { return r }
        r.soc = d.soc
        r.acIn = d.acChargePower + d.bypassPower
        r.dcIn = d.dcInputPower + d.usbCInputPower
        r.acOut = d.acOutputPower
        r.dcOut = d.portOutputPower
        r.gridVoltage = d.gridPresent ? plausibleVoltage(d.gridVoltage) : 0
        if acOn == true { r.acMode = d.gridPresent ? "Grid passthrough" : "Inverter (from battery)" }
        r.reportedEta = d.eta
        return r
    }

    // MARK: Frames

    /// `11 fc 00 00 00 50 CRC`: read all 80 registers of one kind.
    static func readRequest(_ function: UInt8) -> [UInt8] {
        withCRC([address, function, 0, 0, 0, UInt8(registerCount)])
    }

    /// `11 06 RR RR VV VV CRC`: write one holding register.
    static func writeRequest(_ register: UInt16, value: UInt16) -> [UInt8] {
        withCRC([address, writeSingle, UInt8(register >> 8), UInt8(register & 0xFF),
                 UInt8(value >> 8), UInt8(value & 0xFF)])
    }

    static func withCRC(_ body: [UInt8]) -> [UInt8] {
        let crc = crc16(body)
        return body + [UInt8(crc >> 8), UInt8(crc & 0xFF)]
    }
}

// MARK: - Frame reassembly

/// One checked Modbus frame from the station.
struct FossibotFrame: Equatable {
    enum Kind: Equatable {
        case registers(function: UInt8, values: [UInt16])
        case write(register: UInt16, value: UInt16)
        case exception(function: UInt8, code: UInt8)
    }
    var kind: Kind

    /// Function code without the exception bit.
    var function: UInt8 {
        switch kind {
        case .registers(let f, _): f
        case .write: FossibotDriver.writeSingle
        case .exception(let f, _): f
        }
    }
}

/// Rebuilds frames from notifications. A 168-byte answer comes in one notification
/// with a large MTU but in several with a small one. Frames are found by their own
/// header and checked by CRC; a partial frame older than two seconds is dropped.
struct FossibotFrameAssembler {
    static let staleAfter: TimeInterval = 2
    private(set) var buffer: [UInt8] = []
    private(set) var crcErrors = 0
    private var lastFeed: Date?

    mutating func feed(_ data: [UInt8], now: Date) -> [FossibotFrame] {
        if let last = lastFeed, !buffer.isEmpty, now.timeIntervalSince(last) > Self.staleAfter {
            buffer.removeAll()
        }
        lastFeed = now
        buffer += data
        var frames: [FossibotFrame] = []
        while let frame = take() { frames.append(frame) }
        return frames
    }

    /// Total length of the frame at the head of the buffer: 0 = not a frame, nil = need more bytes.
    private func expectedLength() -> Int? {
        guard buffer.count >= 2 else { return nil }
        let function = buffer[1]
        switch function {
        case FossibotDriver.readHolding, FossibotDriver.readInput:
            guard buffer.count >= 6 else { return nil }
            let start = Int(buffer[2]) << 8 | Int(buffer[3])
            let count = Int(buffer[4]) << 8 | Int(buffer[5])
            // Only full reads of 0-79 are ever requested. Anything else is a false
            // header inside data, and waiting for it would stall the real frame.
            guard start == 0, count == FossibotDriver.registerCount else { return 0 }
            return 8 + 2 * count
        case FossibotDriver.writeSingle:
            return 8
        default:
            return function & 0x80 != 0 ? 5 : 0
        }
    }

    private mutating func take() -> FossibotFrame? {
        while true {
            if let i = buffer.firstIndex(of: FossibotDriver.address) {
                buffer.removeFirst(i)
            } else {
                buffer.removeAll()
            }
            guard let total = expectedLength() else { return nil }
            if total == 0 {
                buffer.removeFirst()
                continue
            }
            guard buffer.count >= total else { return nil }
            let raw = Array(buffer[0..<total])
            let crc = crc16(raw[0..<(total - 2)])
            guard crc == UInt16(raw[total - 2]) << 8 | UInt16(raw[total - 1]) else {
                crcErrors += 1
                buffer.removeFirst()
                continue
            }
            buffer.removeFirst(total)
            return Self.parse(raw)
        }
    }

    static func parse(_ raw: [UInt8]) -> FossibotFrame {
        let function = raw[1]
        if function & 0x80 != 0 {
            return FossibotFrame(kind: .exception(function: function & 0x7F, code: raw[2]))
        }
        if function == FossibotDriver.writeSingle {
            return FossibotFrame(kind: .write(register: UInt16(raw[2]) << 8 | UInt16(raw[3]),
                                              value: UInt16(raw[4]) << 8 | UInt16(raw[5])))
        }
        let count = Int(raw[4]) << 8 | Int(raw[5])
        let values = (0..<count).map { UInt16(raw[6 + 2 * $0]) << 8 | UInt16(raw[7 + 2 * $0]) }
        return FossibotFrame(kind: .registers(function: function, values: values))
    }
}

// MARK: - Live data (input registers 0-79)

/// The input-register values the menu needs, decoded as brightems_ble's `decode_input`
/// and `derive_flows` do.
struct FossibotLiveData: Equatable {
    var regs: [UInt16]

    init(_ regs: [UInt16]) {
        // A short block would be a firmware oddity; pad so reads never trap.
        self.regs = regs + Array(repeating: 0, count: max(0, FossibotDriver.registerCount - regs.count))
    }

    private func r(_ i: Int) -> Double { Double(regs[i]) }

    /// Input 41 (high word) and 42 (low word) form one 32-bit state field.
    var systemState: UInt32 { UInt32(regs[41]) << 16 | UInt32(regs[42]) }
    private func bit(_ n: UInt32) -> Bool { systemState >> n & 1 == 1 }

    var soc: Double { r(56) / 10 }
    var acChargePower: Double { r(3) }
    var dcInputPower: Double { r(4) }
    var usbCInputPower: Double { r(5) }
    var totalInputPower: Double { r(6) }
    /// Includes grid passthrough.
    var acOutputPower: Double { r(20) }
    var totalOutputPower: Double { r(39) }
    /// Input 21 is the grid voltage in 0.1 V, but without AC input it carries a small
    /// state code instead (15 = cold-temperature charge protection).
    var gridVoltage: Double? { regs[21] >= 500 ? r(21) / 10 : nil }
    var timeToFull: Int { Int(regs[58]) }
    var timeToEmpty: Int { Int(regs[59]) }

    var acOn: Bool { bit(27) }
    /// The 12 V outputs (car socket, 5521, XT60 out).
    var dc12On: Bool { bit(26) }
    var usbOn: Bool { bit(25) }
    var gridPresent: Bool { bit(19) }

    /// Light plus every DC and USB port, in watts (ports are in 0.1 W).
    var portOutputPower: Double {
        let ports = [8, 9, 10, 26, 27, 28, 30, 31, 32, 34, 35, 36, 37, 38].reduce(0.0) { $0 + r($1) }
        return ((r(15) + ports / 10) * 10).rounded() / 10
    }

    /// Grid power passed straight to the AC outlets. Only exists while the grid is
    /// present; input 16 (inverter output) reads 0 on these units, so with grid the
    /// whole AC output is passthrough.
    var bypassPower: Double { gridPresent ? max(0, r(20) - r(16)) : 0 }

    /// What the station itself says: inputs 58/59 in minutes. The idle value of 59 can
    /// be garbage (0xABF1 in a published dump), so only the direction the battery is
    /// actually going is used, and only below 99 hours.
    var eta: Eta? {
        let net = totalInputPower - totalOutputPower
        if soc >= 100 && totalInputPower > 0 && net >= 0 { return .charged }
        if net > 0, (1...5940).contains(timeToFull) { return .toFull(minutes: timeToFull) }
        if net < 0, (1...5940).contains(timeToEmpty) { return .toEmpty(minutes: timeToEmpty) }
        return nil
    }
}
