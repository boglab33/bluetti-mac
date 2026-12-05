// EcoFlow power stations over Bluetooth LE: detection, the sign-in handshake
// (encrypt_type 0, 1 and 7), telemetry and output switching.
//
// Ported from rabits/ha-ef-ble (https://github.com/rabits/ha-ef-ble),
// custom_components/ef_ble/eflib/{connection,devicebase,commands}.py and
// eflib/devices/*.py, Apache License 2.0, Copyright (c) rabits and the
// ha-ef-ble contributors. Modified: rewritten in Swift as an I/O-free state
// machine. Cross-checked with arselzer/ecoflow-bluetooth (MIT, Copyright (c)
// 2026 arselzer), docs/reverse-engineering-notes.md.

import Foundation

public final class EcoFlowDriver: StationDriver {
    public static let brand = Brand.ecoflow

    /// EcoFlow's manufacturer company ID in advertisements.
    static let companyID: UInt16 = 0xB5B5

    /// Recognises a station by its manufacturer data: proto version, 16-byte
    /// serial, status, product type, and capability flags at [22] whose bits 3-5
    /// hold the encrypt_type. Offsets here are +2 for the company ID.
    public static func detect(_ ad: Advertisement) -> DetectedStation? {
        guard let m = ad.manufacturerData, m.count >= 3,
              UInt16(m[0]) | UInt16(m[1]) << 8 == companyID else { return nil }
        let body = Array(m.dropFirst(2))
        guard body.count >= 2 else { return nil }
        let serialBytes = body[1..<min(17, body.count)].filter { $0 != 0 }
        guard let serial = String(bytes: serialBytes, encoding: .ascii), !serial.isEmpty,
              let model = EcoFlowModel.forSerial(serial) else { return nil }
        // Short advertisements default to type 7, as in the reference.
        let flags = body.count > 22 ? body[22] : 0b0011_1000
        let encryptType = (flags & 0b0011_1000) >> 3
        return DetectedStation(brand: .ecoflow, model: model.name, serial: serial,
                               info: ["encryptType": String(encryptType)], secret: .ecoflowUserID)
    }

    public static let capacities: [String: Double] =
        Dictionary(EcoFlowModel.all.map { ($0.name, $0.capacity) }, uniquingKeysWith: { a, _ in a })

    public static let gatt: [GattLayout] = [
        // "RFCOMM-like" service 0x0001 (River 2 / Delta 2 and most others).
        GattLayout(service: "0001", notify: "0003", write: "0002"),
        // Nordic UART service.
        GattLayout(service: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E",
                   notify: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E",
                   write: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E"),
    ]

    enum Stage: Equatable {
        case idle, awaitingPublicKey, awaitingKeyInfo, awaitingAuthStatus, authenticating, ready, failed
    }

    let model: EcoFlowModel
    let serial: String
    let userID: String
    let encryptType: Int
    private(set) var stage = Stage.idle
    private(set) var state: EcoFlowState

    private var privateKey: [UInt8] = []
    /// The temporary (type 7, before the session key) or session cipher.
    private(set) var cipher: EcoFlowCipher?
    private var frames = EcoFlowFrameReader()
    private var packets: EcoFlowPacketReader
    private var lastReading: Reading?
    private var lastTimeSync: Date?
    // Delta Pro (gen 1): it has to be told we are awake, then asked for heartbeats.
    private var dormant = true
    private var kitSeen = false
    private var wakeUpSent = false

    public init(station: DetectedStation, secret: String?) throws {
        guard let serial = station.serial, !serial.isEmpty else { throw DriverError("EcoFlow station without a serial number") }
        guard let model = EcoFlowModel.forSerial(serial) ?? EcoFlowModel.named(station.model) else {
            throw DriverError("Unsupported EcoFlow model \(station.model)")
        }
        let userID = (secret ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !userID.isEmpty else { throw DriverError("EcoFlow needs your EcoFlow account user ID") }
        self.serial = serial
        self.model = model
        self.userID = userID
        encryptType = Int(station.info["encryptType"] ?? "7") ?? 7
        state = EcoFlowState(model: model)
        packets = EcoFlowPacketReader(cipher: nil)
    }

    /// Type 7 writes with response; types 0 and 1 without.
    private var withResponse: Bool { encryptType == 7 }

    public func start(now: Date) throws -> [DriverEvent] {
        frames = EcoFlowFrameReader()
        switch encryptType {
        case 0, 1:
            cipher = encryptType == 1 ? EcoFlowCrypto.type1Cipher(serial: serial) : nil
            packets = EcoFlowPacketReader(cipher: cipher)
            stage = .authenticating
            // The reference sends the status query and the sign-in back to back.
            return [try send(authStatusPacket()), try send(authPacket())]
        default:
            let pair = Secp160r1.newKeyPair()
            guard pair.publicKey.count == 40 else { throw DriverError("secp160r1 key generation is not available") }
            privateKey = pair.privateKey
            stage = .awaitingPublicKey
            return [.send(EcoFlowFrame.encode(type: EcoFlowFrame.commandType, payload: [0x01, 0x00] + pair.publicKey),
                          withResponse: true)]
        }
    }

    public func receive(_ data: [UInt8], now: Date) throws -> [DriverEvent] {
        switch stage {
        case .idle, .failed:
            return []
        case .awaitingPublicKey, .awaitingKeyInfo:
            var events: [DriverEvent] = []
            for frame in frames.feed(data) where frame.type == EcoFlowFrame.commandType {
                events += try handshake(frame.payload)
            }
            return events
        default:
            var events: [DriverEvent] = []
            for raw in decode(data) {
                guard let packet = try? EcoFlowPacket.parse(raw, xorPayload: model.xorPayload) else { continue }
                events += try handle(packet, now: now)
                if stage == .failed { break }
            }
            return events
        }
    }

    public func poll(now: Date) -> [DriverEvent] {
        // Only the first-generation Delta Pro has to be asked; the rest push.
        guard model.family == .deltaPro, stage == .ready, !dormant else { return [] }
        let requests: [(dst: UInt8, cmdSet: UInt8, cmdID: UInt8)] = [
            (0x02, 0x20, 0x02), (deltaProMPPT, 0x20, 0x02), (0x04, 0x20, 0x02), (0x03, 0x20, 0x02), (0x03, 0x20, 0x32),
        ]
        return requests.compactMap {
            try? send(EcoFlowPacket(src: 0x21, dst: $0.dst, cmdSet: $0.cmdSet, cmdID: $0.cmdID, payload: [0x00], version: 2))
        }
    }

    public func setOutput(_ output: Output, on: Bool, now: Date) throws -> [DriverEvent] {
        guard stage == .ready else { throw DriverError("The EcoFlow station is not connected yet") }
        return try outputPackets(output, on: on).map { try send($0) }
    }

    // MARK: - Handshake (encrypt_type 7)

    private func handshake(_ payload: [UInt8]) throws -> [DriverEvent] {
        switch stage {
        case .awaitingPublicKey:
            // 01 status curve X(20) Y(20); stations may repeat earlier replies, so check the type.
            guard payload.first == 0x01, payload.count >= 43 else { return [] }
            let peer = Array(payload[3..<43])
            return try didAgree(sharedSecret: try Secp160r1.sharedSecret(privateKey: privateKey, peerPublicKey: peer))
        case .awaitingKeyInfo:
            guard payload.first == 0x02, payload.count >= 33, let temp = cipher else { return [] }
            let plain = try temp.decrypt(Array(payload.dropFirst()))
            guard plain.count >= 18 else { throw DriverError("EcoFlow session key reply too short") }
            let key = try EcoFlowCrypto.sessionKey(seed: Array(plain[16..<18]), srand: Array(plain[0..<16]))
            cipher = EcoFlowCipher(key: key, iv: temp.iv, padding: .pkcs7)
            // Anything buffered so far was handshake data.
            frames = EcoFlowFrameReader()
            stage = .awaitingAuthStatus
            return [try send(authStatusPacket())]
        default:
            return []
        }
    }

    /// After ECDH: the temporary cipher, then ask for the session key info.
    func didAgree(sharedSecret shared: [UInt8]) throws -> [DriverEvent] {
        guard shared.count >= 16 else { throw DriverError("EcoFlow key exchange failed") }
        cipher = EcoFlowCrypto.type7TempCipher(sharedSecret: shared)
        frames = EcoFlowFrameReader()
        stage = .awaitingKeyInfo
        return [.send(EcoFlowFrame.encode(type: EcoFlowFrame.commandType, payload: [0x02]), withResponse: true)]
    }

    // MARK: - Packets

    /// Splits notifications into whole, decrypted inner packets.
    private func decode(_ data: [UInt8]) -> [[UInt8]] {
        guard encryptType == 7 else { return packets.feed(data) }
        guard let cipher else { return [] }
        // Plain command frames are handshake replies some stations repeat late.
        return frames.feed(data).filter { $0.type != EcoFlowFrame.commandType }
            .compactMap { try? cipher.decrypt($0.payload) }
    }

    /// Frames a packet for this station's encrypt_type.
    func send(_ packet: EcoFlowPacket) throws -> DriverEvent {
        let raw = packet.bytes()
        switch encryptType {
        case 0:
            return .send(raw, withResponse: false)
        case 1:
            guard let cipher else { throw DriverError("EcoFlow session not set up") }
            return .send(Array(raw.prefix(5)) + (try cipher.encrypt(Array(raw.dropFirst(5)))), withResponse: false)
        default:
            guard let cipher else { throw DriverError("EcoFlow session not set up") }
            return .send(EcoFlowFrame.encode(type: EcoFlowFrame.protocolType, payload: try cipher.encrypt(raw)), withResponse: true)
        }
    }

    func authStatusPacket() -> EcoFlowPacket {
        EcoFlowPacket(src: 0x21, dst: model.family.authAddress, cmdSet: 0x35, cmdID: 0x89, version: model.family.packetVersion)
    }

    func authPacket() -> EcoFlowPacket {
        EcoFlowPacket(src: 0x21, dst: model.family.authAddress, cmdSet: 0x35, cmdID: 0x86,
                      payload: EcoFlowCrypto.authPayload(userID: userID, serial: serial), version: model.family.packetVersion)
    }

    private func handle(_ packet: EcoFlowPacket, now: Date) throws -> [DriverEvent] {
        let fromAuth = packet.src == model.family.authAddress && packet.cmdSet == 0x35
        switch stage {
        case .awaitingAuthStatus:
            if fromAuth {
                stage = .authenticating
                return [try send(authPacket())]
            }
            return try data(packet, now: now)
        case .authenticating:
            if fromAuth && packet.cmdID == 0x86 {
                if packet.payload == [0x00] {
                    stage = .ready
                    return [.ready]
                }
                stage = .failed
                return [.failed(Self.authFailure(packet.payload))]
            }
            // Other 0x35 replies (the status) do not confirm sign-in; data does.
            if fromAuth { return [] }
            stage = .ready
            return [.ready] + (try data(packet, now: now))
        case .ready:
            return try data(packet, now: now)
        default:
            return []
        }
    }

    static func authFailure(_ payload: [UInt8]) -> String {
        switch payload {
        case [0x01]: return "The station wants a fresh EcoFlow sign-in. Open the EcoFlow app once, then try again."
        case [0x02]: return "The station reported an internal error while signing in. Try again."
        case [0x03]: return "The station is bound to another EcoFlow account. Use that account's user ID."
        case [0x04]: return "The station is not bound to an EcoFlow account yet. Add it in the EcoFlow app first."
        case [0x05]: return "The station could not read the sign-in data. Try again."
        case [0x06]: return "Wrong EcoFlow user ID"
        case [0x07]: return "The EcoFlow account has reached its maximum number of devices."
        default: return "EcoFlow sign-in failed (code \(payload.map { String(format: "%02X", $0) }.joined()))."
        }
    }

    // MARK: - Telemetry

    private func data(_ p: EcoFlowPacket, now: Date) throws -> [DriverEvent] {
        var events: [DriverEvent] = []
        var changed = false
        let key = (p.src, p.cmdSet, p.cmdID)
        switch model.family {
        case .river3, .delta3, .deltaPro3:
            if key == (0x02, 0xFE, 0x15) {
                state.merge(protobuf: p.payload)
                changed = true
            } else if key == (0x35, 0x01, 0x52) && p.payload.isEmpty {
                // The station asks for the time; without an answer it never sends
                // remaining times or settings.
                events += try timeSync(now: now)
            }
        case .river2:
            switch key {
            case (0x02, 0x20, 0x02): state.pd = EcoFlowState.overlay(state.pd, p.payload); changed = true
            case (0x03, 0x20, 0x02): state.ems = EcoFlowState.overlay(state.ems, p.payload); changed = true
            case (0x03, 0x20, 0x32): state.bms = EcoFlowState.overlay(state.bms, p.payload); changed = true
            case (0x05, 0x20, 0x02): state.mppt = EcoFlowState.overlay(state.mppt, p.payload); changed = true
            case (0x04, _, 0x02): state.inv = EcoFlowState.overlay(state.inv, p.payload); changed = true
            default: break
            }
        case .delta2, .delta2Max:
            switch key {
            case (0x02, 0x20, 0x02): state.pd = EcoFlowState.overlay(state.pd, p.payload); changed = true
            case (0x03, 0x20, 0x02): state.ems = EcoFlowState.overlay(state.ems, p.payload); changed = true
            case (_, 0x20, 0x32) where p.payload.first == 0: // slot 0 is the built-in pack
                state.bms = EcoFlowState.overlay(state.bms, p.payload); changed = true
            case (0x04, _, 0x02): state.inv = EcoFlowState.overlay(state.inv, p.payload); changed = true
            case (0x05, 0x20, 0x02): state.mppt = EcoFlowState.overlay(state.mppt, p.payload); changed = true
            default: break
            }
        case .deltaPro:
            switch key {
            case (0x03, 0x03, 0x0E):
                kitSeen = true
            case (0x03, 0x32, 0x05):
                if dormant {
                    // Answer the dormancy status so the station starts answering requests.
                    events.append(try send(EcoFlowPacket(src: 0x21, dst: 0x32, cmdSet: 0x33, cmdID: 0x01, payload: [0x01], version: 2)))
                    dormant = false
                }
            case (0x02, 0x20, 0x02): state.pd = EcoFlowState.overlay(state.pd, p.payload); changed = true
            case (_, 0x20, 0x32) where p.payload.first == 0:
                state.bms = EcoFlowState.overlay(state.bms, p.payload); changed = true
            case (0x03, 0x20, 0x02): state.ems = EcoFlowState.overlay(state.ems, p.payload); changed = true
            case (0x04, 0x20, 0x02): state.inv = EcoFlowState.overlay(state.inv, p.payload); changed = true
            case (deltaProMPPT, 0x20, 0x02): state.mppt = EcoFlowState.overlay(state.mppt, p.payload); changed = true
            default: return []
            }
            if kitSeen && !wakeUpSent {
                wakeUpSent = true
                events.append(try send(EcoFlowPacket(src: 0x21, dst: 0x03, cmdSet: 0x32, cmdID: 0x05, payload: [0x01], version: 2)))
            }
        }
        if changed {
            let reading = state.reading(updated: now)
            if !Self.sameValues(reading, lastReading) {
                lastReading = reading
                events.append(.reading(reading))
            }
        }
        return events
    }

    private static func sameValues(_ a: Reading, _ b: Reading?) -> Bool {
        guard var b else { return false }
        b.updated = a.updated
        return a == b
    }

    /// The Delta Pro's MPPT answers on 0x07 for "R511" serials, 0x05 otherwise.
    private var deltaProMPPT: UInt8 { serial.hasPrefix("R511") ? 0x07 : 0x05 }

    /// UTC time (protobuf, 0x01:0x55), then the RTC answer (0x01:0x52) and RTC
    /// check (0x01:0x53) with `<u32 time><i8 tz hours><i8 tz minutes>`. Repeats
    /// within 30 s are dropped: some stations ask in a tight loop.
    func timeSync(now: Date) throws -> [DriverEvent] {
        if let last = lastTimeSync, now.timeIntervalSince(last) < 30 { return [] }
        lastTimeSync = now
        let seconds = UInt32(max(0, now.timeIntervalSince1970))
        let offset = Double(TimeZone.current.secondsFromGMT(for: now)) / 3600
        let hours = Int(offset)
        // As the reference: the fraction of an hour times 100 (5.5 h gives 5 and 50).
        let minutes = Int((offset - Double(hours)) * 100)
        let rtc = [UInt8(seconds & 0xFF), UInt8(seconds >> 8 & 0xFF), UInt8(seconds >> 16 & 0xFF), UInt8(seconds >> 24),
                   UInt8(bitPattern: Int8(clamping: hours)), UInt8(bitPattern: Int8(clamping: minutes))]
        return [
            try send(EcoFlowPacket(src: 0x21, dst: 0x0B, cmdSet: 0x01, cmdID: 0x55,
                                   payload: EcoFlowProtobuf.field(1, UInt64(seconds)), version: 0x13)),
            try send(EcoFlowPacket(src: 0x21, dst: 0x35, cmdSet: 0x01, cmdID: 0x52, payload: rtc, version: 3)),
            try send(EcoFlowPacket(src: 0x21, dst: 0x35, cmdSet: 0x01, cmdID: 0x53, payload: rtc, version: 3)),
        ]
    }

    // MARK: - Commands

    /// The packets that switch an output. "DC" covers the 12 V outlet and, where
    /// the model has a separate switch, the USB ports, as both feed `dcOut`.
    func outputPackets(_ output: Output, on: Bool) throws -> [EcoFlowPacket] {
        if output == .dc && !model.canSwitchDC { throw DriverError("This EcoFlow model has no DC switch") }
        let v: UInt8 = on ? 1 : 0
        if model.family.isGen3 {
            let F = EcoFlowField.self
            var fields: [Int]
            switch (output, model.family) {
            case (.ac, .deltaPro3): fields = [F.cfgHighACOut, F.cfgLowACOut]
            case (.ac, _): fields = model.hasSecondAC ? [F.cfgACOut, F.cfgAC2Out] : [F.cfgACOut]
            case (.dc, _):
                fields = []
                if model.has12VSwitch { fields.append(F.cfg12VOut) }
                if model.hasUSBSwitch { fields.append(F.cfgUSB) }
            }
            // One ConfigWrite per field, as the reference sends each switch on its own.
            return fields.map {
                EcoFlowPacket(src: 0x20, dst: 0x02, cmdSet: 0xFE, cmdID: 0x11, payload: EcoFlowProtobuf.field($0, UInt64(v)), version: 0x13)
            }
        }
        func gen2(_ dst: UInt8, _ cmdID: UInt8, _ payload: [UInt8]) -> EcoFlowPacket {
            EcoFlowPacket(src: 0x21, dst: dst, cmdSet: 0x20, cmdID: cmdID, payload: payload, version: 2)
        }
        switch output {
        case .ac:
            let dst: UInt8 = model.family == .delta2Max || model.family == .deltaPro ? 0x04 : 0x05
            // [enabled, xboost, …]: 0xFF leaves a setting unchanged.
            return [gen2(dst, 0x42, [v, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])]
        case .dc:
            var out = [gen2(model.family == .deltaPro ? deltaProMPPT : 0x05, 0x51, [v])]
            if model.hasUSBSwitch { out.append(gen2(0x02, 0x22, [v])) }
            return out
        }
    }
}
