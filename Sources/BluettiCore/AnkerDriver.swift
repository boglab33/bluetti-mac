// Anker SOLIX power stations over Bluetooth LE.
//
// Two protocols share this driver:
// - FF09 (C300, C800, C1000, C1000 Gen 2, F2000, F2600, F3800): a negotiation
//   x001…x027 with P-256 ECDH, then AES-128-CBC (key = secret[0..<16],
//   IV = secret[16..<32]) on the "plain outer", or AES-GCM on the "encrypted
//   outer" newer firmware asks for (static pre-key before ECDH, then the ECDH
//   key with nonce = IV[0..<12]). Telemetry is TLV, pushed on change.
// - 757 PowerHouse / F1200: plain 94-byte frames, no handshake, and a wake
//   query every 30 s.
//
// FF09 negotiation ported from flip-dots/SolixBLE (https://github.com/flip-dots/SolixBLE),
// MIT License, Copyright (c) 2026 Harvey Lelliott — SolixBLE/device.py and
// protocols/{session,ecdh,base,outer}.py. 757 / F1200 path ported from
// northmendo/anker-solix-ble (https://github.com/northmendo/anker-solix-ble),
// MIT License, Copyright (c) 2026 northmendo.
import Foundation

public final class AnkerDriver: StationDriver {
    public static let brand = Brand.anker

    public static let capacities: [String: Double] =
        Dictionary(uniqueKeysWithValues: AnkerModel.allCases.map { ($0.rawValue, $0.capacity) })

    /// SolixBLE writes and subscribes by characteristic only and never names the
    /// GATT service holding 8C850002/3, so FF09 (the advertised one) is a guess,
    /// with the 8C850001 sibling as a second guess.
    public static let gatt: [GattLayout] = [
        GattLayout(service: "FF09", notify: notifyUUID, write: writeUUID),
        GattLayout(service: "8C850001-0302-41C5-B46E-CF057C562025", notify: notifyUUID, write: writeUUID),
        GattLayout(service: AnkerPowerHouse.service, notify: "8888", write: "7777"),
    ]
    static let notifyUUID = "8C850003-0302-41C5-B46E-CF057C562025"
    static let writeUUID = "8C850002-0302-41C5-B46E-CF057C562025"

    // MARK: Detection

    public static func detect(_ ad: Advertisement) -> DetectedStation? {
        let services = Set(ad.serviceUUIDs.map { $0.uppercased() })
        let name = ad.name ?? ""
        func has(_ short: String) -> Bool {
            services.contains(short) || services.contains("0000\(short)-0000-1000-8000-00805F9B34FB")
        }
        func hasLong(_ id: String) -> Bool {
            services.contains(id) || services.contains("\(id)-0000-1000-8000-00805F9B34FB")
        }

        // Other Anker transports (legacy 1780 on old F2000 firmware, 2215 on the
        // Prime power bank) use frames we do not speak.
        if has("1780") || has("2215") { return nil }

        let record = AnkerAdvertRecord(manufacturerData: ad.manufacturerData)
        let upper = name.uppercased()

        // 757 PowerHouse / F1200: plain protocol, advertised as "757_PowerHouse".
        if !has("FF09"), hasLong(AnkerPowerHouse.service)
            || upper.contains("POWERHOUSE") && upper.contains("757") || upper.contains("F1200") {
            let model: AnkerModel = upper.contains("F1200") ? .f1200 : .powerHouse757
            return DetectedStation(brand: .anker, model: model.rawValue, info: ["transport": "plain"])
        }

        // FF09 family: the service, the 0xFFFF record or a SOLIX name, and a model we can read.
        guard has("FF09") || record != nil || upper.contains("SOLIX") else { return nil }
        let model = record.flatMap { AnkerModel.byProductType[$0.productType] } ?? AnkerModel.fromName(name)
        guard let model, !model.usesPlainProtocol else { return nil }
        var info = ["transport": "ff09"]
        if let record {
            info["mac"] = record.mac.map { String(format: "%02X", $0) }.joined(separator: ":")
            info["productType"] = String(format: "%04x", record.productType)
            if let cap = record.capability {
                info["outer"] = cap & AnkerAdvertRecord.encryptedNegotiation != 0 ? "encrypted" : "plain"
            }
        }
        return DetectedStation(brand: .anker, model: model.rawValue, info: info)
    }

    // MARK: State

    /// How the negotiation travels: in clear then AES-CBC, or AES-GCM throughout.
    enum Outer: Equatable { case plain, encrypted }

    let model: AnkerModel
    private(set) var outer: Outer
    private let hintKey: String?

    // Hooks so tests can pin the values SolixBLE's tests pin.
    var makeKeyPair: () -> BluettiCrypto.KeyPair = { BluettiCrypto.newKeyPair() }
    var timeZone: TimeZone = .current
    var posixTimeZone: String?
    /// Client id (a2 on the plain outer) and the token registered by x027 (SolixBLE's UUID_STRING).
    var clientID = "b2dc0b17-b75d-4abf-ba6e-ec7c997c23e7"
    var clientToken = "b2dc0b17-b75d-4abf-ba6e-ec7c997c23e7"

    private var stream: AnkerFrameStream
    private var fragments = AnkerFragments()
    private var keyPair: BluettiCrypto.KeyPair?
    /// Session key and IV (CBC uses the IV, GCM its first 12 bytes as nonce).
    private(set) var keys: (key: [UInt8], iv: [UInt8])?
    private(set) var authorized = false
    private var started = false
    private var replied = false
    private var deviceMTU: UInt16?
    private var authMethod: UInt8?
    private(set) var serial: String?
    private var lastActivity: Date?
    private var confirmDeadline: Date?
    private var lastStatusRequest: Date?
    private var lastWake: Date?
    private var tags = AnkerTags()
    private var lastReading: Reading?

    /// Seconds without a negotiation reply before the opening is sent again (SolixBLE: 15).
    static let negotiationRetry: TimeInterval = 15
    /// Status requests are not sent more often than this; the station also pushes on change.
    static let statusInterval: TimeInterval = 10
    static let wakeInterval: TimeInterval = 30

    public init(station: DetectedStation, secret: String?) throws {
        guard let model = AnkerModel(rawValue: station.model) else {
            throw DriverError("Unsupported Anker model \(station.model)")
        }
        self.model = model
        stream = AnkerFrameStream(kind: model.usesPlainProtocol ? .powerHouse : .solix)
        hintKey = station.info["mac"] ?? station.serial
        if station.info["outer"] == "encrypted" {
            outer = .encrypted
        } else if station.info["outer"] == nil, let hintKey, AnkerOuterHints.prefersEncrypted(hintKey) {
            outer = .encrypted
        } else {
            outer = .plain
        }
    }

    deinit {
        // Hardened firmware refuses the plain opening by dropping the link before
        // any reply (SolixBLE then reconnects on the encrypted outer). Remember it
        // for the next connection in this process; alternate if both stay silent.
        if started, !replied, !model.usesPlainProtocol, let hintKey {
            AnkerOuterHints.set(hintKey, encrypted: outer == .plain)
        }
    }

    // MARK: StationDriver

    public func start(now: Date) throws -> [DriverEvent] {
        started = true
        if model.usesPlainProtocol {
            lastWake = now
            authorized = true
            return [.send(AnkerPowerHouse.wakeQuery, withResponse: false), .ready]
        }
        return try open(now: now)
    }

    public func receive(_ data: [UInt8], now: Date) throws -> [DriverEvent] {
        var events: [DriverEvent] = []
        for frame in stream.append(data) {
            if model.usesPlainProtocol {
                if let r = AnkerPowerHouse.reading(frame, model: model, now: now) { events += emit(r) }
                continue
            }
            guard let parsed = AnkerFrame(bytes: frame) else { continue }
            events += try handle(parsed, now: now)
        }
        return events
    }

    public func poll(now: Date) -> [DriverEvent] {
        if model.usesPlainProtocol {
            if let lastWake, now.timeIntervalSince(lastWake) < Self.wakeInterval { return [] }
            lastWake = now
            return [.send(AnkerPowerHouse.wakeQuery, withResponse: false)]
        }
        if !authorized {
            if let confirmDeadline {
                // Waiting for the button press; the grant arrives by itself.
                guard now > confirmDeadline else { return [] }
                self.confirmDeadline = nil
                return [.failed("Press the button on the station to confirm the connection, then try again")]
            }
            if started, let lastActivity, now.timeIntervalSince(lastActivity) > Self.negotiationRetry {
                return (try? open(now: now)) ?? []
            }
            return []
        }
        guard model.pollsStatus else { return [] }
        if let lastStatusRequest, now.timeIntervalSince(lastStatusRequest) < Self.statusInterval { return [] }
        return (try? statusRequest(now: now)) ?? []
    }

    public func setOutput(_ output: Output, on: Bool, now: Date) throws -> [DriverEvent] {
        guard let type = model.outputTypes[output] else {
            throw DriverError("The \(model.rawValue) cannot switch its \(output == .ac ? "AC" : "DC") output")
        }
        guard authorized else { throw DriverError("Not connected to the station yet") }
        if model.usesPlainProtocol {
            return [.send(AnkerPowerHouse.controlQuery, withResponse: false),
                    .send(AnkerPowerHouse.toggle(UInt8(type), on: on), withResponse: false)]
        }
        return [try sessionCommand(type, [(0xA1, [0x21]), (0xA2, [0x01, on ? 1 : 0])], now: now)]
    }

    // MARK: Negotiation

    /// Starts (or restarts) a negotiation with x001.
    private func open(now: Date) throws -> [DriverEvent] {
        keys = nil
        keyPair = nil
        authorized = false
        confirmDeadline = nil
        lastActivity = now
        return [try negotiation(0x001, [(0xA1, AnkerClock.timestamp(now))], clientID: true)]
    }

    /// A negotiation request: flagged encrypted on the encrypted outer or once
    /// keys exist; the plain outer inserts the client id as a2 after a1.
    func negotiation(_ type: UInt16, _ items: [(UInt8, [UInt8])], clientID withID: Bool = false) throws -> DriverEvent {
        var items = items
        if withID, outer == .plain {
            items.insert((0xA2, Array(clientID.utf8)), at: 1)
        }
        let encrypted = outer == .encrypted || keys != nil
        let frame = AnkerFrame(pattern: AnkerFrame.negotiationPattern,
                               command: (encrypted ? AnkerFrame.encryptedFlag : 0) | type,
                               payload: try seal(AnkerParams.encode(items)))
        return .send(frame.encoded(), withResponse: true)
    }

    /// A session command (`03000F`), always flagged encrypted, with the typed timestamp `fe`.
    func sessionCommand(_ type: UInt16, _ items: [(UInt8, [UInt8])], now: Date) throws -> DriverEvent {
        let payload = AnkerParams.encode(items + [(0xFE, [0x03] + AnkerClock.timestamp(now))])
        let frame = AnkerFrame(pattern: AnkerFrame.sessionPattern, command: AnkerFrame.encryptedFlag | type,
                               payload: try seal(payload))
        return .send(frame.encoded(), withResponse: true)
    }

    private func statusRequest(now: Date) throws -> [DriverEvent] {
        lastStatusRequest = now
        return [try sessionCommand(0x040, [(0xA1, [0x21])], now: now)]
    }

    private func seal(_ plain: [UInt8]) throws -> [UInt8] {
        switch (outer, keys) {
        case (.plain, nil): return plain
        case let (.plain, k?): return try AnkerCipher.cbcEncrypt(key: k.key, iv: k.iv, plain)
        case let (.encrypted, k?): return try AnkerCipher.gcmSeal(key: k.key, nonce: Array(k.iv.prefix(12)), plain)
        case (.encrypted, nil):
            return try AnkerCipher.gcmSeal(key: AnkerCipher.staticKey, nonce: AnkerCipher.staticNonce, plain)
        }
    }

    private func open(sealed: [UInt8]) throws -> [UInt8] {
        switch (outer, keys) {
        case (.plain, nil): return sealed
        case let (.plain, k?): return try AnkerCipher.cbcDecrypt(key: k.key, iv: k.iv, sealed)
        case let (.encrypted, k?): return try AnkerCipher.gcmOpen(key: k.key, nonce: Array(k.iv.prefix(12)), sealed)
        case (.encrypted, nil):
            return try AnkerCipher.gcmOpen(key: AnkerCipher.staticKey, nonce: AnkerCipher.staticNonce, sealed)
        }
    }

    private func handle(_ frame: AnkerFrame, now: Date) throws -> [DriverEvent] {
        var payload = frame.payload
        if frame.fragmented {
            guard let whole = fragments.add(frame) else { return [] }
            payload = whole
        }
        if frame.channel == AnkerFrame.negotiationChannel {
            guard started else { return [] }
            // A reply we cannot open is noise (or a stale session); ignore it.
            guard let plain = try? (frame.encrypted ? open(sealed: payload) : payload) else { return [] }
            replied = true
            lastActivity = now
            return try negotiationReply(frame.messageType, AnkerParams(parsing: plain), now: now)
        }
        guard AnkerFrame.sessionChannels.contains(frame.channel),
              model.telemetryTypes.contains(frame.messageType) else { return [] }
        guard let plain = try? (frame.encrypted ? open(sealed: payload) : payload) else { return [] }
        var events: [DriverEvent] = []
        // A session push we could decrypt proves the station accepted us.
        if frame.encrypted, keys != nil, !authorized {
            events += becomeAuthorized(now: now)
        }
        for (tag, value) in AnkerParams(parsing: plain).values {
            tags.values[tag] = value
        }
        return events + emit(model.reading(tags, now: now))
    }

    private func negotiationReply(_ type: UInt16, _ p: AnkerParams, now: Date) throws -> [DriverEvent] {
        let ts = AnkerClock.timestamp(now)
        switch type {
        case 0x801:
            return [try negotiation(0x003, [(0xA1, ts), (0xA3, [0x20]), (0xA4, [0x00, 0xF0])], clientID: true)]
        case 0x803:
            if let mtu = p[0xA2], mtu.count >= 2 { deviceMTU = UInt16(mtu[0]) | UInt16(mtu[1]) << 8 }
            authMethod = p[0xA5]?.first
            return [try negotiation(0x029, [(0xA1, ts)], clientID: true)]
        case 0x829:
            if let s = p[0xA4] { serial = String(decoding: s.filter { $0 >= 0x20 && $0 < 0x7F }, as: UTF8.self) }
            // ECDH: method 0x40 on the plain outer, 0x44 on the encrypted one (the
            // firmware tests a5 & 0x44). The encrypted outer echoes the device MTU and auth mode.
            var items: [(UInt8, [UInt8])] = [(0xA1, ts), (0xA3, [0x20])]
            if outer == .plain {
                items += [(0xA4, [0x00, 0xF0]), (0xA5, [0x40])]
            } else {
                let mtu = deviceMTU ?? 0xF000
                items += [(0xA4, [UInt8(mtu & 0xFF), UInt8(mtu >> 8)]), (0xA5, [0x44])]
                if let authMethod { items.append((0xA6, [authMethod])) }
            }
            return [try negotiation(0x005, items, clientID: true)]
        case 0x805:
            let pair = makeKeyPair()
            keyPair = pair
            return [try negotiation(0x021, [(0xA1, pair.publicKey)])]
        case 0x821:
            guard let pair = keyPair, let peer = p[0xA1], peer.count == 64 else { return [] }
            let secret = try pair.sharedSecret(peerPublicKey: peer)
            keys = (Array(secret[0..<16]), Array(secret[16..<32]))
            let posix = posixTimeZone ?? AnkerClock.posixString(timeZone, at: now)
            var events = [try negotiation(0x022, [
                (0xA1, ts), (0xA3, AnkerClock.secondsWest(timeZone, at: now)), (0xA5, Array(posix.utf8)),
            ], clientID: true)]
            // The plain outer is authorised by the key exchange itself.
            if outer == .plain { events += becomeAuthorized(now: now) }
            return events
        case 0x822:
            guard !authorized else { return [] }
            return [try negotiation(0x027, [(0xA1, ts), (0xA2, Array(clientToken.utf8))])]
        case 0x827:
            // The reply to x027 and the grant pushed after a button press are the same message.
            switch p.status {
            case 0x00:
                return authorized ? [] : becomeAuthorized(now: now)
            case 0x09:
                // The station waits for its button; keep the link open for its window.
                var window = 30
                if let a1 = p[0xA1], a1.count >= 2 { window = Int(a1[0]) | Int(a1[1]) << 8 }
                confirmDeadline = now.addingTimeInterval(TimeInterval(max(window, 10)))
                return []
            default:
                let code = p.status.map { String(format: "%02X", $0) } ?? "none"
                return [.failed("The station refused the connection (status \(code)). Close the Anker app and try again")]
            }
        default:
            return []
        }
    }

    private func becomeAuthorized(now: Date) -> [DriverEvent] {
        authorized = true
        confirmDeadline = nil
        var events: [DriverEvent] = [.ready]
        if let type = model.subscribeType, let e = try? sessionCommand(type, [(0xA1, [0x21])], now: now) {
            events.append(e)
            if type == 0x040 { lastStatusRequest = now }
        }
        if model.pollsStatus, let more = try? statusRequest(now: now) { events += more }
        return events
    }

    /// Emits the reading only when a value changed (the timestamp alone does not count).
    private func emit(_ reading: Reading) -> [DriverEvent] {
        var previous = lastReading
        previous?.updated = reading.updated
        if previous == reading { return [] }
        lastReading = reading
        return [.reading(reading)]
    }
}

/// Which outer each station (by MAC) last needed, for this process only.
enum AnkerOuterHints {
    private static let lock = NSLock()
    private static var encrypted: Set<String> = []

    static func prefersEncrypted(_ key: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return encrypted.contains(key)
    }

    static func set(_ key: String, encrypted value: Bool) {
        lock.lock(); defer { lock.unlock() }
        if value { encrypted.insert(key) } else { encrypted.remove(key) }
    }
}
