// Anker SOLIX power station models: how to recognise them, their telemetry
// tags and their output commands.
//
// FF09 models ported from flip-dots/SolixBLE (https://github.com/flip-dots/SolixBLE),
// MIT License, Copyright (c) 2026 Harvey Lelliott — SolixBLE/factory.py and
// devices/{c300,c300dc,c800,c1000,c1000g2,f2000,f2600,f3800}.py.
// 757 / F1200 ported from northmendo/anker-solix-ble
// (https://github.com/northmendo/anker-solix-ble), MIT License,
// Copyright (c) 2026 northmendo — anker_ble/protocol.py and docs/PROTOCOL.md.
import Foundation

enum AnkerModel: String, CaseIterable {
    case c300 = "C300"
    case c300DC = "C300 DC"
    case c800 = "C800"
    case c1000 = "C1000"
    case c1000Gen2 = "C1000 Gen 2"
    case f2000 = "F2000"
    case f2600 = "F2600"
    case f3800 = "F3800"
    /// 757 PowerHouse and its rebrand, the SOLIX F1200: plain protocol, no handshake.
    case powerHouse757 = "757"
    case f1200 = "F1200"

    /// Usable capacity in Wh (manufacturer figures; expansion batteries not counted).
    var capacity: Double {
        switch self {
        case .c300, .c300DC: 288
        case .c800: 768
        case .c1000: 1056
        case .c1000Gen2: 1024
        case .f2000: 2048
        case .f2600: 2560
        case .f3800: 3840
        case .powerHouse757, .f1200: 1229
        }
    }

    var usesPlainProtocol: Bool { self == .powerHouse757 || self == .f1200 }

    /// Message types that carry telemetry. `0x300` counts on every model;
    /// `0x840` is the reply to the status request (cmd `4040`).
    var telemetryTypes: Set<UInt16> {
        switch self {
        case .c1000Gen2: [0x300, 0x421, 0x900]
        default: [0x300, 0x402, 0x405, 0x840]
        }
    }

    /// Models that answer the status request `4040` with full telemetry ("polled status updates").
    var pollsStatus: Bool {
        switch self {
        case .c300, .c800, .c1000, .f2000, .f2600: true
        default: false
        }
    }

    /// Sent once after authorisation: the C1000 Gen 2 streams nothing until `4100`,
    /// the F3800 subscribes with `4040`.
    var subscribeType: UInt16? {
        switch self {
        case .c1000Gen2: 0x100
        case .f3800: 0x040
        default: nil
        }
    }

    /// Session message type of each output switch.
    var outputTypes: [Output: UInt16] {
        switch self {
        case .c300DC: [.dc: 0x04B]
        case .c1000Gen2: [.ac: 0x101, .dc: 0x102]
        case .powerHouse757, .f1200: [.ac: 0x86, .dc: 0x87]
        default: [.ac: 0x04A, .dc: 0x04B]
        }
    }

    // MARK: Recognition

    /// Advertised `product_type` → model (factory.py; power stations only).
    static let byProductType: [UInt16: AnkerModel] = [
        0xB118: .c1000Gen2, 0xB119: .c1000Gen2, // A1763, A1765
        0xB106: .f3800, 0xB112: .f3800,         // A1790, A1790P
        0xB103: .c800,                          // A1753 / A1754 / A1755
    ]

    /// Part numbers seen in Prime-style names (`A1761_ABCD`), from the model docstrings.
    static let byPartNumber: [String: AnkerModel] = [
        "A1722": .c300, "A1728": .c300DC, "A1753": .c800, "A1754": .c800, "A1755": .c800,
        "A1761": .c1000, "A1763": .c1000Gen2, "A1765": .c1000Gen2, "A1780": .f2000,
        "A1781": .f2600, "A1790": .f3800, "A1790P": .f3800,
    ]

    /// Model from an advertised name such as "Anker SOLIX C1000" or "SOLIX C1000X Gen 2".
    static func fromName(_ name: String) -> AnkerModel? {
        let n = name.uppercased()
        if let part = n.split(separator: "_").first, let m = byPartNumber[String(part)] { return m }
        if n.contains("C1000"), n.contains("GEN 2") || n.contains("GEN2") || n.contains("PLUS") { return .c1000Gen2 }
        if n.contains("C300") && n.contains("DC") { return .c300DC }
        let order: [(String, AnkerModel)] = [
            ("C1000", .c1000), ("C300", .c300), ("C800", .c800), ("F3800", .f3800),
            ("F2600", .f2600), ("F2000", .f2000), ("767", .f2000),
        ]
        return order.first { n.contains($0.0) }?.1
    }

    // MARK: Telemetry

    /// The reading for this model from merged telemetry tags (FF09 models).
    func reading(_ t: AnkerTags, now: Date) -> Reading {
        var r = Reading(model: rawValue, updated: now)
        r.brand = .anker
        r.canSwitch = Set(outputTypes.keys)
        var time: Int?        // tenths of an hour to full or empty
        var charging: Int?    // 0 idle, 1 discharging, 2 charging
        switch self {
        case .c300:
            r.soc = t.number(0xBB)
            r.acIn = t.number(0xA5)
            r.acOut = t.number(0xA6)
            r.dcIn = t.number(0xAC)
            r.dcOut = t.sum([0xA7, 0xA8, 0xA9, 0xAA, 0xAB])
            r.acOn = t.port(0xB7)
            r.dcOn = t.port(0xC1)
            time = t.int(0xA4)
            charging = t.int(0xBA)
        case .c300DC:
            r.soc = t.number(0xB7)
            r.dcIn = t.number(0xAB)
            r.dcOut = t.sum([0xA4, 0xA5, 0xA6, 0xA7, 0xA8, 0xA9, 0xAA])
            r.dcOn = t.port(0xBF)
            time = t.int(0xA3)
            charging = t.int(0xB6)
        case .c800:
            r.soc = t.number(0xC1)
            r.acIn = t.number(0xA5)
            r.acOut = t.number(0xA6)
            r.dcIn = t.number(0xAE)
            r.dcOut = t.sum([0xA7, 0xA8, 0xA9, 0xAA])
            r.acOn = t.port(0xBB)
            time = t.int(0xA4)
        case .c1000:
            r.soc = t.number(0xC1)
            r.acIn = t.number(0xA5)
            r.acOut = t.number(0xA6)
            r.dcIn = t.number(0xAE)
            // USB ports plus the 12 V port's power (b2 after its status byte).
            r.dcOut = t.sum([0xA7, 0xA8, 0xA9, 0xAA], extra: t.number(0xB2, from: 2))
            r.acOn = t.port(0xBB)
            r.dcOn = t.port(0xB2, from: 1, to: 2)
            time = t.int(0xA4)
        case .c1000Gen2:
            // Each port is `04 <status> <watts LE>`.
            r.soc = t.number(0xA5, from: 3, to: 4)
            r.acIn = t.number(0xA6, from: 3, to: 5)
            r.acOut = t.number(0xA7, from: 2, to: 4)
            r.dcIn = t.number(0xA8, from: 2)
            let ports = [0xAA, 0xAB, 0xAC, 0xAE, 0xB2].compactMap { t.number(UInt8($0), from: 2) }
            r.dcOut = ports.isEmpty ? nil : ports.reduce(0, +)
            r.acOn = t.port(0xA7, from: 1, to: 2)
            r.dcOn = t.port(0xB2, from: 1, to: 2)
        case .f2000, .f2600:
            // F2600 readings confirmed on hardware: a5 is AC wall input, a6 AC
            // sockets, af/b0 the totals. The F2000 map was never fully tested and
            // names these keys differently; we follow the F2600's (it subclasses F2000).
            r.soc = t.number(0xC1)
            r.acIn = t.number(0xA5)
            r.acOut = t.number(0xA6)
            r.dcIn = t.number(0xAE)
            r.dcOut = t.sum([0xA7, 0xA8, 0xA9, 0xAA, 0xAB, 0xAC, 0xAD])
            if self == .f2600 {
                r.acOn = t.port(0xBB)
                r.dcOn = t.port(0xCB)
                charging = t.int(0xBC)
            }
            time = t.int(0xA4)
        case .f3800:
            r.soc = t.number(0xAD)
            r.acIn = t.number(0xA5)
            r.acOut = t.number(0xA6)
            r.dcIn = t.number(0xAE)
            r.dcOut = t.sum([0xA7, 0xA8, 0xA9, 0xAA, 0xAB])
            r.acOn = t.port(0xBC)
            r.dcOn = t.port(0xAC)
            time = t.int(0xA4)
        case .powerHouse757, .f1200:
            break
        }
        r.reportedEta = Self.eta(tenths: time, charging: charging, reading: r)
        return r
    }

    /// The station's own time remaining, in tenths of an hour. 0 and 0xFFFF mean none.
    static func eta(tenths: Int?, charging: Int?, reading r: Reading) -> Eta? {
        guard let tenths, tenths > 0, tenths != 0xFFFF else { return nil }
        let minutes = tenths * 6
        switch charging {
        case 2: return .toFull(minutes: minutes)
        case 1: return .toEmpty(minutes: minutes)
        default:
            if r.totalIn > r.totalOut { return .toFull(minutes: minutes) }
            if r.totalOut > r.totalIn { return .toEmpty(minutes: minutes) }
            return nil
        }
    }
}

/// Telemetry tags (raw bytes after the length, type byte first) read the way
/// SolixBLE's `_parse_int` does: a little-endian slice, by default from byte 1.
struct AnkerTags {
    var values: [UInt8: [UInt8]] = [:]

    func int(_ tag: UInt8, from: Int = 1, to: Int? = nil) -> Int? {
        guard let v = values[tag] else { return nil }
        // Python slices never fail: clamp to the value.
        let lo = min(from, v.count), hi = max(lo, min(to ?? v.count, v.count))
        var n = 0
        for (i, b) in v[lo..<hi].enumerated() where i < 8 {
            n |= Int(b) << (8 * i)
        }
        return n
    }

    func number(_ tag: UInt8, from: Int = 1, to: Int? = nil) -> Double? {
        int(tag, from: from, to: to).map(Double.init)
    }

    /// Sum of the tags present; nil when none is.
    func sum(_ tags: [UInt8], extra: Double? = nil) -> Double? {
        let parts = tags.compactMap { number($0) } + [extra].compactMap { $0 }
        return parts.isEmpty ? nil : parts.reduce(0, +)
    }

    /// PortStatus: 1 = output on, 0 = off; anything else (2 = input) is unknown.
    func port(_ tag: UInt8, from: Int = 1, to: Int? = nil) -> Bool? {
        switch int(tag, from: from, to: to) {
        case 1: true
        case 0: false
        default: nil
        }
    }
}

/// The 757 / F1200 plain protocol: `09 FF 00 00 01 | type | cmd | length LE16 | payload | sum % 256`.
enum AnkerPowerHouse {
    static let service = "0159F5DA"
    /// Wake / status query; the app writes it on connect and every 30 s so the BMS keeps reporting.
    static let wakeQuery: [UInt8] = [0x08, 0xEE, 0x00, 0x00, 0x00, 0x01, 0x01, 0x0A, 0x00, 0x02]
    /// The app sends this before output toggles; without it the unit ignored them.
    static let controlQuery: [UInt8] = [0x08, 0xEE, 0x00, 0x00, 0x00, 0x01, 0x02, 0x0A, 0x00, 0x03]
    static let telemetryLength = 94

    /// `08 EE 00 00 00 02 <cmd> 0B 00 <0|1> <sum>` (cmd 0x86 AC, 0x87 DC).
    static func toggle(_ command: UInt8, on: Bool) -> [UInt8] {
        let body: [UInt8] = [0x08, 0xEE, 0x00, 0x00, 0x00, 0x02, command, 0x0B, 0x00, on ? 1 : 0]
        return body + [ankerSum8(body)]
    }

    /// Decodes a 94-byte telemetry frame (offsets verified against the unit's display).
    static func reading(_ f: [UInt8], model: AnkerModel, now: Date) -> Reading? {
        guard f.count == telemetryLength else { return nil }
        func u16(_ o: Int) -> Double { Double(Int(f[o]) | Int(f[o + 1]) << 8) }
        var r = Reading(model: model.rawValue, updated: now)
        r.brand = .anker
        r.acIn = u16(19)
        r.acOut = u16(21)
        r.dcIn = u16(37)
        // Only the total output is known; DC (12 V + USB) is the rest.
        r.dcOut = max(0, u16(41) - u16(21))
        r.soc = Double(f[64])
        r.canSwitch = [.ac, .dc]
        return r
    }
}
