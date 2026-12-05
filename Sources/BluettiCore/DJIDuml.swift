// DJI Power BLE protocol codec: DUML v1 frames, the original Power 1000's
// transport cipher, keyed configuration records and the 0x61 power report.
//
// Ported from zuyan9/ha-dji-power-ble (custom_components/dji_power_ble/duml.py,
// device.py and docs/protocol.md, commit 01a5be9), licensed under the BSD Zero
// Clause License (0BSD). That repository carries no copyright line. Only the
// parts the menu needs are ported: framing, authentication, the power report,
// the port switch list (0x0D) and the station rules (0x0E).

import Foundation

enum DJIDuml {
    /// Address of the app (sender of requests) and of the station.
    static let appAddress: UInt8 = 0x02
    static let stationAddress: UInt8 = 0xAB
    static let commandSet: UInt8 = 0x5A

    static let getCommand: UInt8 = 0x60
    static let reportCommand: UInt8 = 0x61
    static let settingsCommand: UInt8 = 0x62
    static let setCommand: UInt8 = 0x63
    static let authCommand: UInt8 = 0x6A

    static let powerSwitchKey: UInt8 = 0x0D
    static let rulesKey: UInt8 = 0x0E

    /// Station rule with which DJI Home offers per-port USB and SDC switches.
    static let portSwitchRule = 11
    /// Station rule that makes port writes carry the whole switch list.
    static let fullListRule = 21

    /// Keys DJI Home reads at connection: base info, network, charge limits,
    /// reserve, display, power switches, rules and timezone.
    static let initialConfigKeys: [UInt8] = [0x00, 0x02, 0x05, 0x06, 0x0C, 0x0D, 0x0E, 0x15]

    /// The client rules record DJI Home 1.6.9 sends with each SET: a u16 LE text
    /// length, then ASCII hex.
    static let clientRules: [UInt8] = [0x0C, 0x00] + Array("1e00efffff3f".utf8)

    // MARK: - Checksums

    /// DUML header CRC8: reflected polynomial 0x8C, initial value 0x77.
    static func crc8<C: Collection>(_ data: C) -> UInt8 where C.Element == UInt8 {
        var value: UInt8 = 0x77
        for byte in data {
            value ^= byte
            for _ in 0..<8 { value = value & 1 != 0 ? (value >> 1) ^ 0x8C : value >> 1 }
        }
        return value
    }

    /// DUML frame CRC16: reflected polynomial 0x8408, initial value 0x3692.
    static func crc16<C: Collection>(_ data: C) -> UInt16 where C.Element == UInt8 {
        var value: UInt16 = 0x3692
        for byte in data {
            value ^= UInt16(byte)
            for _ in 0..<8 { value = value & 1 != 0 ? (value >> 1) ^ 0x8408 : value >> 1 }
        }
        return value
    }

    // MARK: - Original Power 1000 transport

    /// Encryption type in the low nibble of the frame attributes.
    static let power1000EncryptionType: UInt8 = 0x06
    // Fixed transport key and IV of the original Power 1000, independent of the pair key.
    static let power1000Key = hexBytes("c2ffbc72909d78a160082c3c256e28365899c3d374fc3e6078ea7fbf533fdf29")
    static let power1000IV = hexBytes("bf85b37e2b370a4ab754768d04e6e3d6")

    /// AES-256-CBC with PKCS#7 padding.
    static func encryptPower1000(_ payload: [UInt8]) throws -> [UInt8] {
        guard !payload.isEmpty else { throw DriverError("cannot encrypt an empty payload") }
        let pad = 16 - payload.count % 16
        return try AESCBC.encrypt(key: power1000Key, iv: power1000IV,
                                  data: payload + [UInt8](repeating: UInt8(pad), count: pad))
    }

    /// Reverses `encryptPower1000`, checking every padding byte.
    static func decryptPower1000(_ payload: [UInt8]) throws -> [UInt8] {
        guard !payload.isEmpty, payload.count % 16 == 0 else {
            throw DriverError("encrypted payload must contain complete AES blocks")
        }
        let plain = try AESCBC.decrypt(key: power1000Key, iv: power1000IV, data: payload)
        let pad = Int(plain[plain.count - 1])
        guard (1...16).contains(pad), plain.suffix(pad).allSatisfy({ $0 == UInt8(pad) }) else {
            throw DriverError("invalid encrypted payload padding")
        }
        return Array(plain.dropLast(pad))
    }

    // MARK: - Pair key

    /// The 32-character hex pair key as the lower-case ASCII bytes it is sent as, or nil.
    static func normalizePairKey(_ value: String) -> [UInt8]? {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard key.count == 32, key.allSatisfy({ $0.isHexDigit && $0.isASCII }) else { return nil }
        return Array(key.utf8)
    }

    // MARK: - Nested records

    struct TLV: Equatable {
        var tag: UInt16
        var value: [UInt8]
    }

    /// Sequential `tag:u16, length:u16, value` records. Non-strict parsing stops at
    /// a truncated record; strict parsing rejects it and any trailing bytes.
    static func parseTLVs(_ data: [UInt8], strict: Bool = false) throws -> [TLV] {
        var records: [TLV] = []
        var offset = 0
        while offset + 4 <= data.count {
            let tag = u16(data, offset)
            let end = offset + 4 + Int(u16(data, offset + 2))
            if end > data.count {
                if strict { throw DriverError("record exceeds its container") }
                break
            }
            records.append(TLV(tag: tag, value: Array(data[(offset + 4)..<end])))
            offset = end
        }
        if strict && offset != data.count { throw DriverError("trailing bytes in record container") }
        return records
    }

    private static func values(_ records: [TLV], _ tag: UInt16) -> [[UInt8]] {
        records.filter { $0.tag == tag }.map(\.value)
    }

    // MARK: - Keyed configuration (0x60 / 0x62 / 0x63)

    /// The 16-byte header: record slot, marker 0x0010, Unix time in ms, padding.
    static func keyedHeader(timestampMs: UInt64) -> [UInt8] {
        var header: [UInt8] = [0x00, 0x00, 0x10, 0x00]
        for i in 0..<8 { header.append(UInt8(truncatingIfNeeded: timestampMs >> (8 * UInt64(i)))) }
        return header + [0, 0, 0, 0]
    }

    /// A keyed SET body: header, then `key, 0x10, length:u16, value` per entry.
    static func keyedPayload(_ entries: [(UInt8, [UInt8])], timestampMs: UInt64) -> [UInt8] {
        var payload = keyedHeader(timestampMs: timestampMs)
        for (key, value) in entries {
            payload += [key, 0x10] + le16(value.count) + value
        }
        return payload
    }

    /// A GET body: operation 0, then each key followed by 0x10.
    static func getPayload(_ keys: [UInt8]) -> [UInt8] {
        [0x00] + keys.flatMap { [$0, 0x10] }
    }

    /// Parses the keyed records of a 0x60 response, 0x62 report or 0x63 ACK.
    static func keyedValues(_ payload: [UInt8]) throws -> [UInt8: [UInt8]] {
        // Check the shared header first: its timestamp can contain the GET marker.
        let body: [UInt8]
        if payload.count >= 16 && payload[2] == 0x10 && payload[3] == 0x00 {
            body = Array(payload[16...])
        } else if payload.count >= 20 && payload[6] == 0x10 && payload[7] == 0x00 {
            body = Array(payload[20...]) // GET response: u32 status, then the header
        } else {
            body = payload
        }
        var values: [UInt8: [UInt8]] = [:]
        var offset = 0
        while offset + 4 <= body.count {
            let end = offset + 4 + Int(u16(body, offset + 2))
            guard body[offset + 1] == 0x10, end <= body.count else { throw DriverError("malformed keyed record") }
            values[body[offset]] = Array(body[(offset + 4)..<end])
            offset = end
        }
        guard offset == body.count else { throw DriverError("trailing bytes in keyed payload") }
        return values
    }

    /// Checks that a 0x63 ACK has a zero status for every written key.
    static func setAccepted(_ payload: [UInt8], keys: [UInt8]) -> Bool {
        guard let statuses = try? keyedValues(payload) else { return false }
        return keys.allSatisfy { statuses[$0] == [0, 0, 0, 0] }
    }

    // MARK: - Power switches (key 0x0D)

    /// One reported port switch. Types: 2 AC, 3 USB-A, 4 USB-C, 5 SDC, 6 SDC Lite,
    /// 7 car outlet. Switch: 1 on, 2 off.
    struct SwitchRow: Equatable {
        var type: UInt8
        var seq: UInt8
        var sw: UInt8
    }

    static func parsePowerSwitches(_ value: [UInt8]) throws -> [SwitchRow] {
        var rows: [SwitchRow] = []
        for record in try parseTLVs(value, strict: true) {
            let row = record.value
            guard row.count >= 3 else { throw DriverError("power-switch record must contain at least three bytes") }
            guard !rows.contains(where: { $0.type == row[0] && $0.seq == row[1] }) else {
                throw DriverError("duplicate power-switch type and sequence")
            }
            rows.append(SwitchRow(type: row[0], seq: row[1], sw: row[2]))
        }
        return rows
    }

    /// The station rules: a u16 LE text length and ASCII hex (maybe NUL-ended)
    /// holding a u16 LE rule count and a little-endian mask. Text shorter than
    /// four characters means no rules, as in DJI Home.
    static func parseRules(_ value: [UInt8]) throws -> [Int] {
        guard value.count >= 2, value.count == 2 + Int(u16(value, 0)) else {
            throw DriverError("rules record length does not match its text")
        }
        let text = value[2...].prefix { $0 != 0 }
        guard text.count >= 4 else { return [] }
        guard text.count % 2 == 0, let string = String(bytes: text, encoding: .ascii),
              string.allSatisfy(\.isHexDigit) else {
            throw DriverError("rules record is not hexadecimal text")
        }
        let bytes = hexBytes(string)
        let count = Int(u16(bytes, 0))
        let mask = Array(bytes.dropFirst(2))
        return (0..<count).filter { n in n / 8 < mask.count && mask[n / 8] >> (n % 8) & 1 == 1 }
    }

    /// SET payload switching the given rows, keeping every other byte. With the
    /// full-list rule the whole list goes out; otherwise only the first target row
    /// (callers send one SET per row). Rows are re-tagged 0x000D as DJI Home does.
    static func switchSetPayload(current: [UInt8], targets: [SwitchRow], on: Bool, fullList: Bool,
                                 timestampMs: UInt64) throws -> [UInt8] {
        var rows: [[UInt8]] = []
        for record in try parseTLVs(current, strict: true) {
            var row = record.value
            let isTarget = row.count >= 3 && targets.contains { $0.type == row[0] && $0.seq == row[1] }
            if isTarget { row[2] = on ? 1 : 2 }
            if fullList || isTarget { rows.append(row) }
            if !fullList && isTarget { break }
        }
        guard !rows.isEmpty else { throw DriverError("switch is absent from the current snapshot") }
        let value = rows.flatMap { le16(Int(powerSwitchKey)) + le16($0.count) + $0 }
        return keyedPayload([(powerSwitchKey, value), (rulesKey, clientRules)], timestampMs: timestampMs)
    }

    // MARK: - Power report (0x61)

    /// One interface record. Groups: 1 AC input ("power"), 2 AC, 3 USB, 4 SDC,
    /// 5 car outlet, 6 XT60.
    struct Port: Equatable {
        var group: UInt8
        var seq: UInt8
        var type: UInt8
        var switchState: UInt8
        var outputW: Int
        var inputW: Int
    }

    struct Report: Equatable {
        /// Battery percentage, 0–100.
        var batteryPercent: Double?
        /// Minutes to full (time type 1) or to empty (0 or 2).
        var durationMin: Int?
        var timeType: UInt8?
        /// Station totals.
        var outputW: Int?
        var inputW: Int?
        /// Nil when the report has no power record.
        var ports: [Port]?
    }

    /// Decodes a battery and power push. Battery and power records can come separately.
    static func parseReport(_ payload: [UInt8]) -> Report {
        // Pushes have the 16-byte keyed header; accept a bare record tree too.
        let body = payload.count >= 20 && payload[2] == 0x10 && payload[3] == 0x00 ? Array(payload[16...]) : payload
        let top = (try? parseTLVs(body)) ?? []
        var report = Report()

        if let battery = values(top, 0x3020).first, battery.count >= 9 {
            report.batteryPercent = Double(u16(battery, 0)) / 100
            report.durationMin = Int(u16(battery, 2))
            report.timeType = battery[4]
        }

        guard let power = values(top, 0x3030).first, power.count >= 4 else { return report }
        report.outputW = Int(u16(power, 0))
        report.inputW = Int(u16(power, 2))
        var ports: [Port] = []
        for container in values((try? parseTLVs(Array(power[4...]))) ?? [], 0x3031) {
            for group in values((try? parseTLVs(container)) ?? [], 0x3032) where !group.isEmpty {
                for wrapper in values((try? parseTLVs(Array(group[1...]))) ?? [], 0x3033) {
                    for port in values((try? parseTLVs(wrapper)) ?? [], 0x3034) where port.count >= 7 {
                        ports.append(Port(group: group[0], seq: port[0], type: port[1], switchState: port[2],
                                          outputW: Int(u16(port, 3)), inputW: Int(u16(port, 5))))
                    }
                }
            }
        }
        report.ports = ports
        return report
    }

    // MARK: - Byte helpers

    static func u16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    static func le16(_ value: Int) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)]
    }

    static func hexBytes(_ hex: String) -> [UInt8] {
        var out: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex, let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) {
            out.append(UInt8(hex[index..<next], radix: 16) ?? 0)
            index = next
        }
        return out
    }
}

/// One DUML v1 frame:
/// `55 | len lo | ver<<2 + len hi | CRC8 | sender | receiver | seq LE16 | attributes | cmd set | cmd | payload | CRC16 LE`.
struct DJIFrame: Equatable {
    var source: UInt8
    var destination: UInt8
    var sequence: UInt16
    /// Bit 7 marks a response; the low nibble is the payload encryption type.
    var flags: UInt8
    var commandSet: UInt8
    var commandID: UInt8
    var payload: [UInt8]
    var version: UInt8 = 1

    var encryptionType: UInt8 { flags & 0x0F }
    var isResponse: Bool { flags & 0x80 != 0 }

    func encode() -> [UInt8] {
        let body: [UInt8] = [source, destination, UInt8(sequence & 0xFF), UInt8(sequence >> 8),
                             flags, commandSet, commandID] + payload
        let length = body.count + 6 // payload limit (1 KiB) is far above anything sent here
        let prefix: [UInt8] = [0x55, UInt8(length & 0xFF), version << 2 | UInt8((length >> 8) & 0x03)]
        let frame = prefix + [DJIDuml.crc8(prefix)] + body
        let crc = DJIDuml.crc16(frame)
        return frame + [UInt8(crc & 0xFF), UInt8(crc >> 8)]
    }

    /// Validates and decodes one complete frame.
    static func decode(_ frame: [UInt8]) -> DJIFrame? {
        guard frame.count >= 13, frame[0] == 0x55,
              Int(frame[1]) | Int(frame[2] & 0x03) << 8 == frame.count,
              frame[3] == DJIDuml.crc8(frame[0..<3]),
              DJIDuml.u16(frame, frame.count - 2) == DJIDuml.crc16(frame[0..<(frame.count - 2)])
        else { return nil }
        return DJIFrame(source: frame[4], destination: frame[5], sequence: DJIDuml.u16(frame, 6),
                        flags: frame[8], commandSet: frame[9], commandID: frame[10],
                        payload: Array(frame[11..<(frame.count - 2)]), version: frame[2] >> 2)
    }
}

/// Reassembles frames from notifications, which can split frames at any byte
/// or carry several, and resynchronises on the next valid 0x55 frame.
struct DJIFrameStream {
    private var buffer: [UInt8] = []

    mutating func feed(_ data: [UInt8]) -> [DJIFrame] {
        buffer += data
        var frames: [DJIFrame] = []
        while !buffer.isEmpty {
            guard let start = buffer.firstIndex(of: 0x55) else { buffer.removeAll(); break }
            buffer.removeFirst(start)
            guard buffer.count >= 4 else { break }
            let length = Int(buffer[1]) | Int(buffer[2] & 0x03) << 8
            if length < 13 { buffer.removeFirst(); continue }
            guard buffer.count >= length else { break }
            // A false 0x55 inside corrupt data must not swallow a valid frame after it.
            guard let frame = DJIFrame.decode(Array(buffer[0..<length])) else { buffer.removeFirst(); continue }
            buffer.removeFirst(length)
            frames.append(frame)
        }
        return frames
    }
}
