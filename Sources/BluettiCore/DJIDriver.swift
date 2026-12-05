// DJI Power 1000, 1000 V2, 1000 Mini, 2000 and Auro 2000 Elite over BLE.
//
// Ported from zuyan9/ha-dji-power-ble (custom_components/dji_power_ble/device.py,
// duml.py and docs/protocol.md, commit 01a5be9), licensed under the BSD Zero
// Clause License (0BSD). That repository carries no copyright line.
//
// Session: subscribe, then authenticate with command 0x6A (operation 0 returns a
// 4-byte challenge; operation 1 echoes it with the 32-character pair key from the
// DJI Home account). After that the station pushes power reports (0x61) and
// settings reports (0x62) by itself; the driver reads the port switches once and
// acknowledges each settings report as DJI Home does.

import Foundation

public final class DJIDriver: StationDriver {
    public static let brand = Brand.dji

    /// Manufacturer (company) ID 0x08AA, little-endian as CoreBluetooth reports it.
    static let companyID: [UInt8] = [0xAA, 0x08]
    /// Model codes in the manufacturer data. Other DJI products share the company ID.
    static let models: [UInt8: String] = [
        0x91: "1000", 0x97: "1000 V2", 0x98: "1000 Mini", 0x94: "2000", 0x9E: "Auro 2000 Elite",
    ]
    /// The original Power 1000 encrypts every payload with a fixed AES-256 key.
    static let encryptedModelCode: UInt8 = 0x91

    public static func detect(_ ad: Advertisement) -> DetectedStation? {
        if let data = ad.manufacturerData, data.count >= 4, Array(data.prefix(2)) == companyID {
            guard let model = models[data[2]] else { return nil }
            var info = ["modelCode": String(format: "%02X", data[2]),
                        // Bit 4: bound to a DJI Home account, so a pair key exists.
                        "bound": data[3] & 0x10 != 0 ? "1" : "0"]
            if data.count >= 11 {
                info["mac"] = data[5..<11].map { String(format: "%02X", $0) }.joined(separator: ":")
            }
            return DetectedStation(brand: .dji, model: model, info: info, secret: .djiPairKey)
        }
        // Some scanners drop manufacturer data; only this name was seen on hardware.
        if let name = ad.name, name.hasPrefix("Power1000Mini-") {
            return DetectedStation(brand: .dji, model: "1000 Mini", secret: .djiPairKey)
        }
        return nil
    }

    /// Nominal capacities from DJI's specifications (not in the reference).
    /// The Auro 2000 Elite is left out until its capacity is confirmed.
    public static let capacities: [String: Double] = [
        "1000": 1024, "1000 V2": 1024, "1000 Mini": 1008, "2000": 2048,
    ]

    /// Prefer a002 when both services exist.
    public static let gatt: [GattLayout] = [
        GattLayout(service: "A002", notify: "C305", write: "C304"),
        GattLayout(service: "FFF0", notify: "FFF4", write: "FFF5"),
    ]

    private enum Phase { case idle, awaitingChallenge, awaitingResult, ready, failed }

    private let station: DetectedStation
    private let pairKey: [UInt8]
    private let encrypted: Bool
    private var stream = DJIFrameStream()
    private var sequence: UInt16 = 0x1000
    private var phase = Phase.idle
    private var authAttempts = 0
    private var authSequence: UInt16?

    // State kept across partial updates.
    private var soc: Double?
    private var timeType: UInt8?
    private var durationMin: Int?
    private var acIn: Double?
    private var dcIn: Double?
    private var acOut: Double?
    private var dcOut: Double?
    /// Raw 0x0D value and its rows; nil until read or when malformed.
    private var switchValue: [UInt8]?
    private var switches: [DJIDuml.SwitchRow]?
    /// Station rules; nil while unknown. Some stations send them only in 0x62 reports.
    private var rules: [Int]?
    private var lastReading: Reading?

    // A switch request: fresh read of 0x0D/0x0E, then one or more SETs, then a readback.
    private var pendingSwitch: (output: Output, on: Bool)?
    private var switchReadSequence: UInt16?
    private var setSequence: UInt16?
    private var queuedSets: [[UInt8]] = []

    public init(station: DetectedStation, secret: String?) throws {
        guard let secret, !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DriverError("DJI pair key needed")
        }
        guard let key = DJIDuml.normalizePairKey(secret) else {
            throw DriverError("The DJI pair key must be exactly 32 hexadecimal characters")
        }
        self.station = station
        self.pairKey = key
        if let code = station.info["modelCode"] {
            encrypted = UInt8(code, radix: 16) == Self.encryptedModelCode
        } else {
            encrypted = station.model == Self.models[Self.encryptedModelCode]
        }
    }

    public func start(now: Date) throws -> [DriverEvent] {
        stream = DJIFrameStream()
        authAttempts = 0
        return try startBind()
    }

    public func receive(_ data: [UInt8], now: Date) throws -> [DriverEvent] {
        var events: [DriverEvent] = []
        for frame in stream.feed(data) where frame.commandSet == DJIDuml.commandSet {
            events += try handle(frame, now: now)
        }
        if phase == .ready, let reading = makeReading(now: now), !sameValues(reading, lastReading) {
            lastReading = reading
            events.append(.reading(reading))
        }
        return events
    }

    /// The station pushes reports by itself; the reference sends no keep-alive.
    public func poll(now: Date) -> [DriverEvent] { [] }

    public func setOutput(_ output: Output, on: Bool, now: Date) throws -> [DriverEvent] {
        guard phase == .ready else { throw DriverError("The station is not connected yet") }
        guard canSwitch.contains(output) else {
            throw DriverError("This DJI Power station does not offer that switch")
        }
        // Like the reference, read the switch list and rules fresh before writing.
        pendingSwitch = (output, on)
        queuedSets = []
        let (seq, request) = try makeRequest(DJIDuml.getCommand,
                                             DJIDuml.getPayload([DJIDuml.powerSwitchKey, DJIDuml.rulesKey]))
        switchReadSequence = seq
        return [request]
    }

    // MARK: - Frames

    private func handle(_ frame: DJIFrame, now: Date) throws -> [DriverEvent] {
        var events: [DriverEvent] = []
        // DJI Home acknowledges every settings report addressed to it.
        if frame.commandID == DJIDuml.settingsCommand, frame.destination == DJIDuml.appAddress,
           !frame.isResponse, frame.flags & 0x60 != 0 {
            events.append(try settingsAck(for: frame))
        }
        guard let payload = decode(frame) else { return events }

        switch frame.commandID {
        case DJIDuml.authCommand where frame.isResponse && frame.sequence == authSequence:
            events += try handleAuth(payload)
        case DJIDuml.reportCommand:
            apply(DJIDuml.parseReport(payload))
        case DJIDuml.settingsCommand where !frame.isResponse:
            applyConfig(payload)
        case DJIDuml.getCommand where frame.isResponse:
            applyConfig(payload)
            if frame.sequence == switchReadSequence {
                switchReadSequence = nil
                events += try sendSwitchSets(now: now)
            }
        case DJIDuml.setCommand where frame.isResponse && frame.sequence == setSequence:
            setSequence = nil
            let accepted = DJIDuml.setAccepted(payload, keys: [DJIDuml.powerSwitchKey, DJIDuml.rulesKey])
            if accepted, !queuedSets.isEmpty {
                let (seq, request) = try makeRequest(DJIDuml.setCommand, queuedSets.removeFirst())
                setSequence = seq
                events.append(request)
            } else {
                // The ACK only means accepted; read the switches back to show the real state.
                queuedSets = []
                events.append(try makeRequest(DJIDuml.getCommand, DJIDuml.getPayload([DJIDuml.powerSwitchKey])).1)
            }
        default:
            break
        }
        return events
    }

    /// The payload in plain text, or nil for an encryption this model does not use.
    private func decode(_ frame: DJIFrame) -> [UInt8]? {
        switch frame.encryptionType {
        case 0: return frame.payload
        case DJIDuml.power1000EncryptionType where encrypted: return try? DJIDuml.decryptPower1000(frame.payload)
        default: return nil
        }
    }

    private func makeRequest(_ command: UInt8, _ payload: [UInt8]) throws -> (UInt16, DriverEvent) {
        sequence &+= 1
        var flags: UInt8 = 0x20
        var body = payload
        if encrypted {
            body = try DJIDuml.encryptPower1000(payload)
            flags |= DJIDuml.power1000EncryptionType
        }
        let frame = DJIFrame(source: DJIDuml.appAddress, destination: DJIDuml.stationAddress, sequence: sequence,
                             flags: flags, commandSet: DJIDuml.commandSet, commandID: command, payload: body)
        return (sequence, .send(frame.encode(), withResponse: true))
    }

    /// Reply payload 01 with the report's sequence, addresses reversed.
    private func settingsAck(for report: DJIFrame) throws -> DriverEvent {
        var payload: [UInt8] = [0x01]
        var flags: UInt8 = 0x80
        if encrypted {
            payload = try DJIDuml.encryptPower1000(payload)
            flags |= DJIDuml.power1000EncryptionType
        }
        let ack = DJIFrame(source: report.destination, destination: report.source, sequence: report.sequence,
                           flags: flags, commandSet: report.commandSet, commandID: report.commandID,
                           payload: payload, version: report.version)
        return .send(ack.encode(), withResponse: true)
    }

    // MARK: - Authentication

    private func startBind() throws -> [DriverEvent] {
        authAttempts += 1
        phase = .awaitingChallenge
        let (seq, request) = try makeRequest(DJIDuml.authCommand, [0x00])
        authSequence = seq
        return [request]
    }

    private func handleAuth(_ payload: [UInt8]) throws -> [DriverEvent] {
        let status = payload.first.map { String(format: "%02X", $0) } ?? "missing"
        switch phase {
        case .awaitingChallenge:
            guard payload.count >= 5, payload[0] == 0 else {
                phase = .failed
                return [.failed("The DJI Power station did not start pairing (status \(status)). "
                                + "Close DJI Home on other devices and try again.")]
            }
            phase = .awaitingResult
            let (seq, request) = try makeRequest(DJIDuml.authCommand, [0x01] + payload[1..<5] + pairKey + [0x00])
            authSequence = seq
            return [request]
        case .awaitingResult:
            if payload.first == 0 {
                phase = .ready
                authSequence = nil
                let (_, request) = try makeRequest(DJIDuml.getCommand, DJIDuml.getPayload(DJIDuml.initialConfigKeys))
                return [.ready, request]
            }
            // Status 03 gets one fresh handshake on the same connection.
            if payload.first == 3, payload.count >= 5, authAttempts < 2 {
                return try startBind()
            }
            phase = .failed
            return [.failed("The DJI Power station rejected the pair key (status \(status)). "
                            + "Check the key; if it is right, power-cycle the station.")]
        default:
            return []
        }
    }

    // MARK: - State

    private func apply(_ report: DJIDuml.Report) {
        if let percent = report.batteryPercent {
            soc = percent
            timeType = report.timeType
            durationMin = report.durationMin
        }
        guard let ports = report.ports else { return }
        // Group 1 is the AC input port; a report can omit idle ports, which read 0.
        let acInput = ports.filter { $0.group == 1 }.reduce(0) { $0 + $1.inputW }
        acIn = Double(acInput)
        // Everything else coming in (SDC solar/car, XT60, USB-C) is DC input.
        dcIn = Double(max(0, (report.inputW ?? 0) - acInput))
        acOut = Double(ports.filter { $0.group == 2 }.reduce(0) { $0 + $1.outputW })
        // USB, SDC, car outlet and XT60 outputs.
        dcOut = Double(ports.filter { (3...6).contains($0.group) }.reduce(0) { $0 + $1.outputW })
    }

    /// Takes switches and rules from any keyed record that carries them.
    private func applyConfig(_ payload: [UInt8]) {
        guard let values = try? DJIDuml.keyedValues(payload) else { return }
        if let value = values[DJIDuml.powerSwitchKey] {
            if let rows = try? DJIDuml.parsePowerSwitches(value) {
                switchValue = value
                switches = rows
            } else {
                switchValue = nil
                switches = nil
            }
        }
        // A reply without rules keeps the last ones; a malformed record makes them unknown.
        if let value = values[DJIDuml.rulesKey] {
            rules = try? DJIDuml.parseRules(value)
        }
    }

    private var acRow: DJIDuml.SwitchRow? {
        switches?.first { $0.type == 2 && $0.seq == 1 && ($0.sw == 1 || $0.sw == 2) }
    }

    /// DC rows: car outlets always; USB-A/C only when the station offers them (rule 11).
    /// SDC ports are left alone: they also carry solar and car-charger input.
    private var dcRows: [DJIDuml.SwitchRow] {
        let usbOffered = rules?.contains(DJIDuml.portSwitchRule) ?? false
        return (switches ?? []).filter {
            ($0.sw == 1 || $0.sw == 2) && ($0.type == 7 || (usbOffered && ($0.type == 3 || $0.type == 4)))
        }
    }

    /// Writes need known rules: they choose between a full-list and a one-row SET.
    private var canSwitch: Set<Output> {
        guard rules != nil else { return [] }
        var outputs: Set<Output> = []
        if acRow != nil { outputs.insert(.ac) }
        if !dcRows.isEmpty { outputs.insert(.dc) }
        return outputs
    }

    private func sendSwitchSets(now: Date) throws -> [DriverEvent] {
        guard let (output, on) = pendingSwitch else { return [] }
        pendingSwitch = nil
        guard let current = switchValue, let rules else { return [] }
        let targets = output == .ac ? (acRow.map { [$0] } ?? []) : dcRows
        guard !targets.isEmpty else { return [] }
        let timestamp = UInt64(max(0, now.timeIntervalSince1970 * 1000))
        let fullList = rules.contains(DJIDuml.fullListRule)
        let groups = fullList ? [targets] : targets.map { [$0] }
        var payloads = try groups.map {
            try DJIDuml.switchSetPayload(current: current, targets: $0, on: on, fullList: fullList,
                                         timestampMs: timestamp)
        }
        let (seq, request) = try makeRequest(DJIDuml.setCommand, payloads.removeFirst())
        setSequence = seq
        queuedSets = payloads
        return [request]
    }

    private func makeReading(now: Date) -> Reading? {
        guard soc != nil || acOut != nil || switches != nil else { return nil }
        let dc = dcRows
        var reading = Reading(model: station.model, updated: now, soc: soc, acIn: acIn, dcIn: dcIn,
                              acOut: acOut, dcOut: dcOut, acOn: acRow.map { $0.sw == 1 },
                              dcOn: dc.isEmpty ? nil : dc.contains { $0.sw == 1 }, canSwitch: canSwitch)
        reading.brand = .dji
        if let durationMin {
            switch timeType {
            case 1: reading.reportedEta = (soc ?? 0) >= 100 ? .charged : .toFull(minutes: durationMin)
            case 0, 2: reading.reportedEta = .toEmpty(minutes: durationMin)
            default: break
            }
        }
        return reading
    }

    private func sameValues(_ a: Reading, _ b: Reading?) -> Bool {
        guard var b else { return false }
        b.updated = a.updated
        return a == b
    }
}
