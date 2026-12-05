// Jackery Explorer / HomePower portables over BLE ("HT" advertisements).
//
// Protocol from charlieh0tel/jackerymon (docs/protocol.md, FINDINGS.md,
// crates/jackerymon/src/{frame,status,control,identity}.rs; MIT OR Apache-2.0,
// Copyright (c) 2026 Christopher Hoover; used under MIT) and porcupin26/private_jack
// (README model table, lib/ble_client.py, lib/parser.py; MIT, Copyright (c) 2026
// Porcupin). Rewritten in Swift; see JackeryCodec.swift for the full MIT notice.
//
// No handshake: every packet is encrypted with a per-device key. The key is either
// the one the user enters (jackerymon fetches it from Jackery's cloud once) or,
// failing that, the one private_jack derives from the advertisement.

import Foundation

/// What we know about one Jackery model code (private_jack README, jackerymon identity.rs).
struct JackeryModel {
    var code: Int
    /// Marketing name without the brand.
    var name: String
    /// Nominal capacity in Wh, where known.
    var capacity: Double?
    var hasAC = true
    var hasDC = true
    /// USB and car outputs switch separately (`odcu`/`odcc`) instead of `odc`.
    var splitDC = false
    var cipher: JackeryCipher = .rc4
}

public final class JackeryDriver: StationDriver {
    public static let brand = Brand.jackery

    /// Model codes from private_jack's table (app names in comments). The app names
    /// "Pro2" the v2 line (jackerymon: 12 "E2000Pro2" is the Explorer 2000 v2).
    /// Capacities only where the product is unambiguous.
    static let models: [JackeryModel] = [
        JackeryModel(code: 1, name: "Explorer 3000 Pro", capacity: 3024),                // E3000Pro
        JackeryModel(code: 2, name: "Explorer 2000 Plus", capacity: 2042),               // E2000Plus
        JackeryModel(code: 4, name: "Explorer 300 Plus", capacity: 288, hasAC: false),   // E300Plus
        JackeryModel(code: 5, name: "Explorer 1000 Plus", capacity: 1264, splitDC: true), // E1000Plus
        JackeryModel(code: 6, name: "Explorer 700 Plus", capacity: 680, hasAC: false, splitDC: true),
        JackeryModel(code: 7, name: "Explorer 280 Plus", capacity: 288),                 // E280Plus
        JackeryModel(code: 8, name: "Explorer 1000 v2", capacity: 1070),                 // E1000Pro2
        JackeryModel(code: 9, name: "Explorer 240 v2", capacity: 256, hasAC: false),     // E240
        JackeryModel(code: 10, name: "Explorer 600 Plus", capacity: 632),                // E600Plus
        JackeryModel(code: 12, name: "Explorer 2000 v2", capacity: 2042),                // E2000Pro2
        JackeryModel(code: 13, name: "Explorer 5000 Plus", capacity: 5040, splitDC: true),
        JackeryModel(code: 14, name: "Explorer 3000", capacity: 3072),                   // E3000
        JackeryModel(code: 15, name: "Explorer E900"),                                   // E900
        JackeryModel(code: 16, name: "Explorer E1800"),                                  // E1800
        JackeryModel(code: 17, name: "Explorer 1500 Ultra", hasDC: false),               // E1500Ultra
        JackeryModel(code: 18, name: "Explorer E1100Pro2"),                              // E1100Pro2
        JackeryModel(code: 19, name: "HomePower 3000", capacity: 3072),                  // HP3000
        JackeryModel(code: 20, name: "HomePower 3600", cipher: .aes),                    // HP3600
        JackeryModel(code: 21, name: "Explorer 1500 v2", cipher: .aes),                  // E1500V2
        JackeryModel(code: 22, name: "HomePower 5000 Plus", splitDC: true),              // HP5000Plus
    ]

    static func model(code: Int) -> JackeryModel {
        models.first { $0.code == code } ?? JackeryModel(code: code, name: "Explorer #\(code)")
    }

    public static let capacities: [String: Double] = Dictionary(
        uniqueKeysWithValues: models.compactMap { m in m.capacity.map { (m.name, $0) } })

    /// Service bdee: write ee01 (without response), notify ee02. The bdff/ff01
    /// characteristic is never written by the app (jackerymon FINDINGS.md); private_jack
    /// defines a heartbeat there but never calls it, so it is not used.
    public static let gatt = [GattLayout(service: "BDEE", notify: "EE02", write: "EE01")]

    public static func detect(_ ad: Advertisement) -> DetectedStation? {
        guard let mfr = ad.manufacturerData,
              let service = ad.serviceData.first(where: { isJackeryService($0.key) })?.value,
              let adv = JackeryAdvertisement.decode(manufacturerData: mfr, serviceData: service)
        else { return nil }
        // "HL" (Explorer 2000 Ultra) speaks a different, plain-JSON protocol.
        if let name = ad.name, name == "HL" { return nil }
        var info = [
            "modelCode": String(adv.modelCode),
            "guid": adv.guid.map { String(format: "%02X", $0) }.joined(),
        ]
        if let battery = adv.battery { info["battery"] = String(battery) }
        // The key is optional: without one the driver derives it from serial + GUID.
        return DetectedStation(brand: .jackery, model: model(code: adv.modelCode).name,
                               serial: adv.serial, info: info, secret: .jackeryKey)
    }

    private static func isJackeryService(_ uuid: String) -> Bool {
        let u = uuid.uppercased()
        return u == "BDEE" || u == "0000BDEE-0000-1000-8000-00805F9B34FB"
    }

    // MARK: Connection state

    let model: JackeryModel
    let key: [UInt8]
    /// True when the key came from the advertisement rather than the user.
    let keyIsDerived: Bool
    var cipher: JackeryCipher
    /// Mask / suffix byte source; tests replace it.
    var randomByte: () -> UInt8 = { UInt8.random(in: 1...255) }

    private var buffer: [UInt8] = []
    private var pages: [UInt16: [UInt8]] = [:]
    private var pageKey: (action: UInt8, count: UInt16)?
    /// Every status key seen so far; replies and pushes are partial.
    private(set) var values: [String: Double] = [:]
    private var decodedAny = false
    private var invalidPackets = 0
    private var unansweredPolls = 0
    private var failed = false

    static let statusAction: UInt8 = 6       // read device info (QueryDeviceProperty)
    static let statusType: UInt8 = 3
    static let controlType: UInt8 = 4        // property change, JSON body of one key
    static let maxBuffer = 65_536

    public init(station: DetectedStation, secret: String?) throws {
        let code = station.info["modelCode"].flatMap { Int($0) }
            ?? Self.models.first { $0.name == station.model }?.code
        model = code.map { Self.model(code: $0) } ?? JackeryModel(code: 0, name: station.model)
        cipher = model.cipher
        if let secret = secret?.trimmingCharacters(in: .whitespacesAndNewlines), !secret.isEmpty {
            guard let k = Self.parseKey(secret) else {
                throw DriverError("The Jackery Bluetooth key should be the base64 text Jackery's server gives (e.g. from jackerymon).")
            }
            key = k
            keyIsDerived = false
        } else if let serial = station.serial,
                  let guid = station.info["guid"].flatMap(Self.hexBytes), guid.count == 6 {
            key = jackeryDerivedKey(serial: serial, guid: guid)
            keyIsDerived = true
        } else {
            throw DriverError(Self.needsKeyMessage)
        }
    }

    static let needsKeyMessage = "This Jackery needs its Bluetooth key: the key worked out from its advertisement doesn't work with this firmware. Get the key once with jackerymon (\"jackerymon key\") and enter it in Settings."
    static let wrongKeyMessage = "The Jackery Bluetooth key in Settings doesn't fit this station. Check it (jackerymon key) and try again."
    static let silentMessage = "The Jackery doesn't answer. Close the Jackery app on your phone (only one connection at a time). If it still doesn't answer, it needs its Bluetooth key: get it with jackerymon (\"jackerymon key\") and enter it in Settings."

    /// Base64 as Jackery's cloud returns `bluetoothKey`; hex accepted as a fallback.
    static func parseKey(_ text: String) -> [UInt8]? {
        var b64 = text
        if b64.count % 4 != 0 { b64 += String(repeating: "=", count: 4 - b64.count % 4) }
        if let data = Data(base64Encoded: b64), !data.isEmpty { return [UInt8](data) }
        return hexBytes(text)
    }

    static func hexBytes(_ text: String) -> [UInt8]? {
        let chars = Array(text)
        guard !chars.isEmpty, chars.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        for i in stride(from: 0, to: chars.count, by: 2) {
            guard let b = UInt8(String(chars[i..<i + 2]), radix: 16) else { return nil }
            out.append(b)
        }
        return out
    }

    // MARK: StationDriver

    public func start(now: Date) throws -> [DriverEvent] {
        [statusRequest()]
    }

    public func poll(now: Date) -> [DriverEvent] {
        if failed { return [] }
        if !decodedAny {
            // A unit that cannot decrypt our request stays silent.
            unansweredPolls += 1
            if unansweredPolls > 5 {
                failed = true
                return [.failed(keyIsDerived ? Self.silentMessage : Self.wrongKeyMessage)]
            }
        }
        return [statusRequest()]
    }

    public func receive(_ data: [UInt8], now: Date) throws -> [DriverEvent] {
        if failed { return [] }
        buffer += data
        if buffer.count > Self.maxBuffer { buffer.removeAll() }
        var events: [DriverEvent] = []
        var changed = false
        while !buffer.isEmpty {
            var outcome = JackeryCodec.decode(buffer, key: key, cipher: cipher)
            if outcome == .invalid, !decodedAny {
                // Model table could be wrong: try the other cipher before giving up.
                let other: JackeryCipher = cipher == .rc4 ? .aes : .rc4
                let retry = JackeryCodec.decode(buffer, key: key, cipher: other)
                if case .frame = retry { cipher = other; outcome = retry }
            }
            switch outcome {
            case .needMore:
                return finish(events, changed: changed, now: now)
            case .invalid:
                // Resynchronise on the next notification.
                buffer.removeAll()
                invalidPackets += 1
                if !decodedAny && invalidPackets >= 3 {
                    failed = true
                    events.append(.failed(keyIsDerived ? Self.needsKeyMessage : Self.wrongKeyMessage))
                    return events
                }
            case let .frame(frame, length):
                buffer.removeFirst(length)
                if !decodedAny {
                    decodedAny = true
                    events.append(.ready)
                }
                // Nonzero result: the unit refused a request; the next status read tells the truth.
                guard frame.resultCode == 0, let body = assemble(frame) else { continue }
                if merge(body) { changed = true }
            }
        }
        return finish(events, changed: changed, now: now)
    }

    public func setOutput(_ output: Output, on: Bool, now: Date) throws -> [DriverEvent] {
        guard reading(now: now).canSwitch.contains(output) else {
            throw DriverError("This Jackery can't switch its \(output == .ac ? "AC" : "DC") output over Bluetooth.")
        }
        let v = on ? 1 : 0
        switch output {
        case .ac:
            return [control(action: 13, key: "oac", value: v)]
        case .dc where model.splitDC:
            // USB and car outlets are separate switches on these models.
            return [control(action: 11, key: "odcu", value: v), control(action: 12, key: "odcc", value: v)]
        case .dc:
            return [control(action: 10, key: "odc", value: v)]
        }
    }

    // MARK: Requests

    private func send(action: UInt8, type: UInt8, body: [UInt8]) -> DriverEvent {
        .send(JackeryCodec.encode(action: action, messageType: type, body: body, key: key,
                                  cipher: cipher, random: randomByte()), withResponse: false)
    }

    func statusRequest() -> DriverEvent {
        send(action: Self.statusAction, type: Self.statusType, body: [])
    }

    /// `{"oac":1}` on its action, message type 4 (jackerymon control.rs).
    func control(action: UInt8, key: String, value: Int) -> DriverEvent {
        send(action: action, type: Self.controlType, body: Array("{\"\(key)\":\(value)}".utf8))
    }

    // MARK: Responses

    /// The whole body once every page of a paginated response is in.
    private func assemble(_ frame: JackeryFrame) -> [UInt8]? {
        guard let index = frame.page, let count = frame.pageCount else { return frame.body }
        guard index >= 1, index <= count else { return nil }
        if pageKey.map({ $0.action != frame.action || $0.count != count }) ?? false { pages = [:] }
        pageKey = (frame.action, count)
        pages[index] = frame.body
        guard pages.count == Int(count) else { return nil }
        let body = (1...count).flatMap { pages[$0] ?? [] }
        pages = [:]
        pageKey = nil
        return body
    }

    /// Merges a JSON object body into `values`. Status replies, control echoes (the
    /// resulting state) and action-0 pushes all use the same keys.
    private func merge(_ body: [UInt8]) -> Bool {
        guard !body.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: Data(body)) as? [String: Any]
        else { return false }
        var changed = false
        for (k, v) in object {
            let number: Double?
            if let n = v as? NSNumber { number = n.doubleValue }
            else if let s = v as? String { number = Double(s) }
            else { number = nil }
            if let number, values[k] != number {
                values[k] = number
                changed = true
            }
        }
        return changed
    }

    private func finish(_ events: [DriverEvent], changed: Bool, now: Date) -> [DriverEvent] {
        changed ? events + [.reading(reading(now: now))] : events
    }

    /// The menu's view of `values` (keys: jackerymon docs/protocol.md "Property keys").
    func reading(now: Date) -> Reading {
        var r = Reading(model: model.name, updated: now)
        r.brand = .jackery
        r.soc = values["rb"]
        // DC input = car (cip) + solar (acpsp, tenths of W), as the app adds them.
        let car = values["cip"], solar = values["acpsp"].map { $0 / 10 }
        r.dcIn = car == nil && solar == nil ? nil : (car ?? 0) + (solar ?? 0)
        r.acIn = values["acip"] ?? values["ip"].map { max(0, $0 - (r.dcIn ?? 0)) }
        r.acOn = values["oac"].map { $0 != 0 }
        if let odc = values["odc"] {
            r.dcOn = odc != 0
        } else if values["odcu"] != nil || values["odcc"] != nil {
            r.dcOn = (values["odcu"] ?? 0) != 0 || (values["odcc"] ?? 0) != 0
        }
        // Only total output (op) is reported; give it to the output that is on.
        if let out = values["op"] {
            if r.dcOn == true && r.acOn != true {
                r.acOut = 0
                r.dcOut = out
            } else {
                r.acOut = out
                r.dcOut = r.dcOn == true ? nil : 0
            }
        }
        var switches: Set<Output> = []
        if model.hasAC { switches.insert(.ac) }
        if model.hasDC { switches.insert(.dc) }
        r.canSwitch = switches
        r.reportedEta = eta()
        return r
    }

    /// `it` / `ot` are hours × 10. `ot` sits at its 99.8-99.9 h ceiling on light loads
    /// (FINDINGS.md), so values that high mean "unknown".
    private func eta() -> Eta? {
        let input = values["ip"] ?? 0, output = values["op"] ?? 0
        if input > 0, let it = values["it"], it > 0, it < 990 {
            return .toFull(minutes: Int(it * 6))
        }
        if input == 0, output > 0, let ot = values["ot"], ot > 0, ot < 990 {
            return .toEmpty(minutes: Int(ot * 6))
        }
        return nil
    }
}
