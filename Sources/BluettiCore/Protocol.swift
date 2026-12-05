// Modbus-over-BLE framing used by Bluetti power stations (V1/V2). Encrypted
// stations carry the same frames inside AES frames, see Encryption.swift.
// Same logic as the GNOME extension's lib/protocol.js, ported from bluetti-bt-lib.
//
// Request:  [0x01, fn, addrHi, addrLo, valHi, valLo, crcLo, crcHi]
//   fn 0x03 = read `val` registers from `addr`, fn 0x06 = write `val` to `addr`
// Response: read  -> [0x01, 0x03, byteCount, data..., crcLo, crcHi]
//           write -> echo of the request
//           error -> [0x01, fn | 0x80, code, crcLo, crcHi]

import Foundation

public enum BluettiUUID {
    public static let service = "FF00"
    public static let notify = "FF01"
    public static let write = "FF02"
}

// MARK: - Register maps

public enum FieldType: Sendable {
    case uint, decimal, bool, nonZero, toggle, enumeration, string, swappedString
}

public struct Field: Sendable, Equatable {
    public let name: String
    public let type: FieldType
    public let addr: Int
    public let size: Int
    public var mul: Double? = nil
    public var scale: Int? = nil
    public var min: Double? = nil
    public var max: Double? = nil
    public var enumName: String? = nil
}

public struct DeviceSpec: Sendable {
    public let protocolVersion: Int
    public let fields: [Field]
}

/// A parsed register value.
public enum FieldValue: Equatable, Sendable {
    case number(Double)
    case flag(Bool)
    case text(String)

    public var number: Double? { if case .number(let v) = self { return v } else { return nil } }
    public var flag: Bool? { if case .flag(let v) = self { return v } else { return nil } }
    public var text: String? { if case .text(let v) = self { return v } else { return nil } }
}

// MARK: - Framing

public struct ModbusError: Error, LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct Command: Equatable, Sendable {
    public static let read: UInt8 = 0x03
    public static let write: UInt8 = 0x06

    public let function: UInt8
    public let bytes: [UInt8]
    /// Length of a complete, successful response.
    public let responseSize: Int

    public static func read(_ addr: Int, count: Int) -> Command {
        Command(function: read, bytes: frame(read, addr, count), responseSize: 2 * count + 5)
    }

    public static func write(_ addr: Int, value: Int) -> Command {
        Command(function: write, bytes: frame(write, addr, value), responseSize: 8)
    }

    private static func frame(_ fn: UInt8, _ a: Int, _ b: Int) -> [UInt8] {
        var bytes: [UInt8] = [0x01, fn, UInt8((a >> 8) & 0xff), UInt8(a & 0xff), UInt8((b >> 8) & 0xff), UInt8(b & 0xff)]
        let crc = crc16(bytes)
        bytes.append(UInt8(crc & 0xff))
        bytes.append(UInt8(crc >> 8))
        return bytes
    }

    /// How many bytes the complete response has, given what arrived so far.
    public func expectedSize(_ buffer: [UInt8]) -> Int {
        buffer.count >= 2 && buffer[1] == function | 0x80 ? 5 : responseSize
    }

    /// Validates a complete response and returns its payload.
    public func payload(of resp: [UInt8]) throws -> [UInt8] {
        guard resp.count >= 5 else { throw ModbusError("short response") }
        let crc = crc16(resp[..<(resp.count - 2)])
        guard resp[resp.count - 2] == UInt8(crc & 0xff), resp[resp.count - 1] == UInt8(crc >> 8) else {
            throw ModbusError("bad checksum")
        }
        if resp[1] == function | 0x80 {
            throw ModbusError("device refused the request (code \(resp[2]))")
        }
        guard resp.count == responseSize else { throw ModbusError("unexpected response length \(resp.count)") }
        return function == Command.read ? Array(resp[3..<(resp.count - 2)]) : Array(resp[4..<6])
    }
}

public func crc16<C: Collection>(_ bytes: C) -> UInt16 where C.Element == UInt8 {
    var crc: UInt16 = 0xffff
    for byte in bytes {
        crc ^= UInt16(byte)
        for _ in 0..<8 {
            crc = crc & 1 != 0 ? (crc >> 1) ^ 0xa001 : crc >> 1
        }
    }
    return crc
}

// MARK: - Devices

private let nameRegexes = [deviceNamePattern, extraDeviceNamePattern].map { try! NSRegularExpression(pattern: $0) }

/// Generated maps plus the hand-written ones from ExtraDevices.swift. A
/// generated entry wins if both define the same model, and a generated field
/// wins over an `extraFields` one with the same name.
public let allDevices: [String: DeviceSpec] = devices
    .merging(extraDevices) { generated, _ in generated }
    .reduce(into: [:]) { all, entry in
        let (model, spec) = entry
        let have = Set(spec.fields.map(\.name))
        let extra = (extraFields[model] ?? []).filter { !have.contains($0.name) }
        all[model] = DeviceSpec(protocolVersion: spec.protocolVersion, fields: spec.fields + extra)
    }

/// Model prefix from a BLE name such as "AC200PL2425000061395", or nil.
public func modelFromName(_ name: String?) -> String? {
    guard let name else { return nil }
    let range = NSRange(name.startIndex..., in: name)
    for regex in nameRegexes {
        guard let m = regex.firstMatch(in: name, range: range),
              let r = Range(m.range(at: 1), in: name) else { continue }
        let model = String(name[r])
        if allDevices[model] != nil { return model }
    }
    return nil
}

/// true / false / nil (unknown) from the advertised manufacturer data. Bluetti
/// advertises "BLUETTI" (plain) or "BLUETTE"/"BLUETTF" (encrypted). CoreBluetooth
/// puts the 2-byte company id in front, so look for the marker anywhere.
public func isEncrypted(manufacturerData: [UInt8]?) -> Bool? {
    guard let data = manufacturerData else { return nil }
    let marker = Array("BLUETT".utf8)
    guard data.count > marker.count else { return nil }
    for i in 0...(data.count - marker.count - 1) where Array(data[i..<(i + marker.count)]) == marker {
        switch data[i + marker.count] {
        case UInt8(ascii: "I"): return false
        case UInt8(ascii: "E"), UInt8(ascii: "F"): return true
        default: continue
        }
    }
    return nil
}

public struct ReadGroup: Equatable, Sendable {
    public let addr: Int
    public var count: Int
    public var fields: [Field]

    /// Only extra fields (e.g. grid voltage): a failed read must not lose the
    /// core reading, since some stations may not answer these registers.
    public var isOptional: Bool { fields.allSatisfy { optionalFields.contains($0.name) } }
}

/// Fields that are nice to have but not needed for a reading.
public let optionalFields: Set<String> = ["ac_input_voltage", "grid_p1_voltage"]

/// Merges nearby fields into as few read requests as possible.
public func planReads(_ fields: [Field], maxGap: Int = 8, maxCount: Int = 32) -> [ReadGroup] {
    var groups: [ReadGroup] = []
    for f in fields.sorted(by: { $0.addr < $1.addr }) {
        let end = f.addr + f.size
        if var last = groups.last, f.addr - (last.addr + last.count) <= maxGap, end - last.addr <= maxCount {
            last.count = Swift.max(last.count, end - last.addr)
            last.fields.append(f)
            groups[groups.count - 1] = last
        } else {
            groups.append(ReadGroup(addr: f.addr, count: f.size, fields: [f]))
        }
    }
    return groups
}

private func ascii(_ bytes: [UInt8]) -> String {
    var end = bytes.count
    while end > 0 && bytes[end - 1] == 0 { end -= 1 }
    return String(decoding: bytes[..<end].filter { $0 < 0x80 }, as: UTF8.self)
}

private func inRange(_ f: Field, _ v: Double) -> Bool {
    (f.min == nil || v >= f.min!) && (f.max == nil || v <= f.max!)
}

/// Parses one field out of a read payload that starts at register `groupAddr`.
/// Returns nil for values bluetti-bt-lib would discard.
public func parseField(_ f: Field, payload: [UInt8], groupAddr: Int) -> FieldValue? {
    let off = 2 * (f.addr - groupAddr)
    guard off >= 0, off + 2 * f.size <= payload.count else { return nil }
    let data = Array(payload[off..<(off + 2 * f.size)])
    let u16 = Int(data[0]) << 8 | Int(data[1])

    switch f.type {
    case .uint:
        let v = f.mul.map { (Double(u16) * $0 * 100).rounded() / 100 } ?? Double(u16)
        return inRange(f, v) && v >= 0 ? .number(v) : nil
    case .decimal:
        let v = Double(u16) / pow(10, Double(f.scale ?? 0)) * (f.mul ?? 1)
        return inRange(f, v) ? .number(v) : nil
    case .bool, .toggle:
        return u16 == 0 || u16 == 1 ? .flag(u16 == 1) : nil
    case .nonZero:
        return .flag(u16 == 1)
    case .enumeration:
        return f.enumName.flatMap { enums[$0]?[u16] }.map { .text($0) }
    case .string:
        return .text(ascii(data))
    case .swappedString:
        var swapped = data
        var i = 0
        while i + 1 < data.count {
            swapped[i] = data[i + 1]
            swapped[i + 1] = data[i]
            i += 2
        }
        return .text(ascii(swapped))
    }
}

public enum FormFactor: String, Sendable {
    case compact, portable, modular, tower, home
}

public func formFactor(_ model: String?) -> FormFactor {
    switch model {
    case "AC200L", "AC200M", "AC200PL": return .portable
    case "AC300", "AC500": return .modular
    case "EP500", "EP500P": return .tower
    case "EP600", "EP760", "EP800", "EP2000", "AP300": return .home
    default: return .compact
    }
}

public enum Output: String, CaseIterable, Sendable {
    case ac, dc
}

/// Register map for a model: fields to poll, and which outputs can be switched.
public struct DeviceProfile: Sendable {
    public let model: String
    public let protocolVersion: Int
    public let reads: [ReadGroup]
    public let switches: [Output: Field]

    public init?(model: String) {
        guard let dev = allDevices[model] else { return nil }
        self.model = model
        protocolVersion = dev.protocolVersion
        var switches: [Output: Field] = [:]
        for (output, name) in [(Output.ac, "ctrl_ac"), (.dc, "ctrl_dc")] {
            if let f = dev.fields.first(where: { $0.name == name }), f.type == .toggle {
                switches[output] = f
            }
        }
        self.switches = switches
        // The device type is only needed once; leave it out of regular polls.
        reads = planReads(dev.fields.filter { $0.name != "device_type" })
    }
}
