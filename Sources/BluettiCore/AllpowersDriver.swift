// ALLPOWERS stations (R600, VOLIX P1800; others read-only).
//
// Ported from dedalodaelus/home-assistant-allpowers-ble (docs/protocol.md,
// custom_components/allpowers_ble/protocol/codec.py, model_support.py),
// MIT License, Copyright (c) 2026 dedalodaelus.
// Cross-checked with madninjaskillz/allpowers-ble (src/allpowers_ble/allpowers_ble.py),
// MIT License, Copyright (c) 2023 James Johnston.
//
// No encryption. Frames are
//
//     A5 65 | 3 envelope bytes | length N | command | N payload bytes | XOR
//
// where the XOR of the whole frame is zero. The station pushes status (command 0x01)
// by itself; the request below nudges it. Settings (0x03) carry the hardware revision.

import Foundation

public final class AllpowersDriver: StationDriver {
    public static let brand = Brand.allpowers

    /// Models whose output command was checked on hardware revision 0.3 (raw 0x03).
    /// Everything else is shown read-only, as the reference does.
    static let writableModels: Set<String> = ["R600", "VOLIX P1800"]
    static let verifiedHardwareRevision: UInt8 = 0x03

    public static func detect(_ ad: Advertisement) -> DetectedStation? {
        guard let raw = ad.name else { return nil }
        let name = raw.trimmingCharacters(in: .whitespaces).uppercased()
        guard let model = modelName(name) else { return nil }
        return DetectedStation(brand: .allpowers, model: model, info: ["name": raw])
    }

    /// Model from an upper-cased advertised name, nil if it is not an ALLPOWERS
    /// station we can read. Names may end in a version ("V2") and a 4-hex-digit id.
    static func modelName(_ name: String) -> String? {
        let tail = #"(?:\s+V\d+(?:\.\d+)*)?(?:\s+[A-F0-9]{4})?$"#
        if matches(name, #"^(?:(?:ALLPOWERS|AP)\s+)?R600"# + tail) { return "R600" }
        if matches(name, #"^VOLIX\s+P1800"# + tail) { return "VOLIX P1800" }
        if matches(name, #"^AP\s+R1500\s+LITE"# + tail) { return "R1500 Lite" }
        if let s = firstGroup(name, #"^AP\s+(S\d{3,4})"# + tail) {
            // The S500 and S700 V2 speak another protocol (reference: rejected).
            return s == "S500" || s == "S700" ? nil : s
        }
        // Other "AP R…" names: same family by name, never verified; read-only.
        if let r = firstGroup(name, #"^AP\s+(R\d{3,4})\b"#) { return r }
        // A generic "ALLPOWERS…" name says nothing about the model. The reference also
        // takes any device with service FFF0, but that UUID is used by countless
        // unrelated gadgets, so a scan here would list them all; it is left out.
        if name.hasPrefix("ALLPOWERS") { return "Power station" }
        return nil
    }

    private static func matches(_ s: String, _ pattern: String) -> Bool {
        s.range(of: pattern, options: .regularExpression) != nil
    }

    private static func firstGroup(_ s: String, _ pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    /// Makers' ratings, for the models whose capacity is certain.
    public static let capacities: [String: Double] = ["R600": 299, "S300": 288]

    public static let gatt: [GattLayout] = [GattLayout(service: "FFF0", notify: "FFF1", write: "FFF2")]

    // MARK: Commands

    /// The status request exactly as captured from the vendor app (it is not a
    /// well-formed frame by the rules above, and is sent as is).
    static let statusRequest: [UInt8] = [0xA5, 0x65, 0xB1, 0x00, 0x01, 0x06, 0x01, 0, 0, 0, 0, 0]
    /// The reference asks every 20 s by default (10 s at the least).
    static let statusInterval: TimeInterval = 20

    /// Output command flags. Note light is 0x20 here but 0x10 in status.
    static let outputDC: UInt8 = 0x01
    static let outputAC: UInt8 = 0x02
    static let outputLight: UInt8 = 0x20

    /// `A5 65 00 B1 01 01 00 <flags> <xor>`: sets DC, AC and light at once.
    static func outputCommand(dc: Bool, ac: Bool, light: Bool) -> [UInt8] {
        var flags: UInt8 = 0
        if dc { flags |= outputDC }
        if ac { flags |= outputAC }
        if light { flags |= outputLight }
        return withXOR([0xA5, 0x65, 0x00, 0xB1, 0x01, 0x01, 0x00, flags])
    }

    static func withXOR(_ body: [UInt8]) -> [UInt8] { body + [body.reduce(0, ^)] }

    // MARK: State

    private let station: DetectedStation
    private var assembler = AllpowersFrameAssembler()
    private var lastRequest: Date?
    private var status: AllpowersStatus?
    private var hardwareRevision: UInt8?

    public init(station: DetectedStation, secret: String?) throws {
        self.station = station
    }

    public func start(now: Date) throws -> [DriverEvent] {
        assembler = AllpowersFrameAssembler()
        status = nil
        hardwareRevision = nil // must come from this session's settings
        lastRequest = now
        return [.ready, .send(Self.statusRequest, withResponse: true)]
    }

    public func receive(_ data: [UInt8], now: Date) throws -> [DriverEvent] {
        var events: [DriverEvent] = []
        for packet in assembler.feed(data, now: now) {
            switch packet {
            case .status(let s):
                status = s
                events.append(.reading(reading(now: now)))
            case .settings(let s):
                hardwareRevision = s.hardwareRevision
                // The switches may have become usable.
                if status != nil { events.append(.reading(reading(now: now))) }
            case .other:
                break
            }
        }
        return events
    }

    public func poll(now: Date) -> [DriverEvent] {
        if let last = lastRequest, now.timeIntervalSince(last) < Self.statusInterval { return [] }
        lastRequest = now
        return [.send(Self.statusRequest, withResponse: true)]
    }

    public func setOutput(_ output: Output, on: Bool, now: Date) throws -> [DriverEvent] {
        guard let s = status else { throw DriverError("No status from the station yet.") }
        guard canSwitch else {
            throw DriverError("Switching is only enabled for the ALLPOWERS R600 and VOLIX P1800 "
                              + "(hardware 0.3) whose commands have been checked.")
        }
        let dc = output == .dc ? on : s.dcOn
        let ac = output == .ac ? on : s.acOn
        // One command sets all outputs, so the others are sent as they are now.
        if dc == s.dcOn && ac == s.acOn { return [] }
        lastRequest = now
        return [.send(Self.outputCommand(dc: dc, ac: ac, light: s.lightOn), withResponse: true),
                .send(Self.statusRequest, withResponse: true)]
    }

    /// Writes only for a verified model and revision, and only when the status has
    /// no flag bits we do not know: the command rewrites every flag, so unknown ones
    /// could not be kept.
    private var canSwitch: Bool {
        guard Self.writableModels.contains(station.model),
              hardwareRevision == Self.verifiedHardwareRevision,
              let s = status else { return false }
        return s.flags & ~AllpowersStatus.knownFlags == 0
    }

    private func reading(now: Date) -> Reading {
        var r = Reading(model: station.model, updated: now, canSwitch: canSwitch ? [.ac, .dc] : [])
        r.brand = .allpowers
        guard let s = status else { return r }
        r.soc = Double(s.battery)
        r.acOn = s.acOn
        r.dcOn = s.dcOn
        // The station reports only total input and total output. Input is shown as AC
        // (wall charging is the usual case); output goes to whichever side is on, and
        // to AC when both are, since the side cannot be told apart.
        let input = Double(s.inputWatts), output = Double(s.outputWatts)
        r.acIn = input
        if s.acOn {
            r.acOut = output
            r.dcOut = s.dcOn ? nil : 0
        } else {
            r.acOut = 0
            r.dcOut = output
        }
        // "Remaining time" is battery time left; it is only trusted while discharging.
        if s.battery >= 100 && input > 0 && input >= output {
            r.reportedEta = .charged
        } else if output > input, (1...5940).contains(s.remainingMinutes) {
            r.reportedEta = .toEmpty(minutes: s.remainingMinutes)
        }
        return r
    }
}

// MARK: - Packets

struct AllpowersStatus: Equatable {
    static let dcMask: UInt8 = 0x01
    static let acMask: UInt8 = 0x02
    static let lightMask: UInt8 = 0x10
    static let knownFlags: UInt8 = dcMask | acMask | lightMask

    var flags: UInt8
    var battery: Int
    var inputWatts: Int
    var outputWatts: Int
    var remainingMinutes: Int

    var dcOn: Bool { flags & Self.dcMask != 0 }
    var acOn: Bool { flags & Self.acMask != 0 }
    var lightOn: Bool { flags & Self.lightMask != 0 }

    /// Payload: flags, battery %, input W (BE16), output W (BE16), minutes (BE16).
    init?(payload p: ArraySlice<UInt8>) {
        guard p.count >= 8 else { return nil }
        let b = Array(p)
        guard b[1] <= 100 else { return nil }
        flags = b[0]
        battery = Int(b[1])
        inputWatts = Int(b[2]) << 8 | Int(b[3])
        outputWatts = Int(b[4]) << 8 | Int(b[5])
        remainingMinutes = Int(b[6]) << 8 | Int(b[7])
    }
}

struct AllpowersSettings: Equatable {
    var flags: UInt8
    var ecoHours: UInt8
    var hardwareRevision: UInt8
    var firmware: UInt8

    /// Payload: flags, ECO timeout h, 2 reserved, hardware version, firmware version.
    init?(payload p: ArraySlice<UInt8>) {
        guard p.count >= 6 else { return nil }
        let b = Array(p)
        flags = b[0]
        ecoHours = b[1]
        hardwareRevision = b[4]
        firmware = b[5]
    }
}

enum AllpowersPacket: Equatable {
    case status(AllpowersStatus)
    case settings(AllpowersSettings)
    case other(command: UInt8)

    static let header: [UInt8] = [0xA5, 0x65]
    static let maxPayload = 128

    /// Decodes one complete frame; nil if the checksum or payload is wrong.
    static func decode(_ frame: [UInt8]) -> AllpowersPacket? {
        guard frame.count >= 8, frame[0] == 0xA5, frame[1] == 0x65,
              frame.count == 8 + Int(frame[5]), frame.reduce(0, ^) == 0 else { return nil }
        let payload = frame[7..<(frame.count - 1)]
        switch frame[6] {
        case 0x01: return AllpowersStatus(payload: payload).map { .status($0) }
        case 0x03: return AllpowersSettings(payload: payload).map { .settings($0) }
        default: return .other(command: frame[6])
        }
    }
}

/// Rebuilds frames from notifications: split frames, several in one, leading noise.
/// The reference's look-ahead recovery is simplified to dropping a partial frame that
/// has waited more than two seconds, as the FOSSiBOT driver does.
struct AllpowersFrameAssembler {
    static let staleAfter: TimeInterval = 2
    static let maxBuffer = 4096
    private(set) var buffer: [UInt8] = []
    private var lastFeed: Date?

    mutating func feed(_ data: [UInt8], now: Date) -> [AllpowersPacket] {
        if let last = lastFeed, !buffer.isEmpty, now.timeIntervalSince(last) > Self.staleAfter {
            buffer.removeAll()
        }
        lastFeed = now
        buffer += data
        if buffer.count > Self.maxBuffer { buffer.removeFirst(buffer.count - Self.maxBuffer) }
        var packets: [AllpowersPacket] = []
        while true {
            guard let start = headerIndex() else {
                // Keep a trailing A5: it may be the start of the next header.
                buffer = buffer.last == 0xA5 ? [0xA5] : []
                break
            }
            buffer.removeFirst(start)
            guard buffer.count >= 7 else { break }
            let length = Int(buffer[5])
            if length > AllpowersPacket.maxPayload {
                buffer.removeFirst()
                continue
            }
            guard buffer.count >= 8 + length else { break }
            if let packet = AllpowersPacket.decode(Array(buffer[0..<(8 + length)])) {
                buffer.removeFirst(8 + length)
                packets.append(packet)
            } else {
                buffer.removeFirst() // bad candidate; look for the next header
            }
        }
        return packets
    }

    private func headerIndex() -> Int? {
        guard buffer.count >= 2 else { return nil }
        return (0..<(buffer.count - 1)).first { buffer[$0] == 0xA5 && buffer[$0 + 1] == 0x65 }
    }
}
