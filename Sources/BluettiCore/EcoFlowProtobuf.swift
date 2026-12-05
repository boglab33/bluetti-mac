// A minimal protobuf reader and writer for EcoFlow's gen3 messages
// (DisplayPropertyUpload in, ConfigWrite / SysUTCSync out). Only top-level
// scalar fields are needed, so SwiftProtobuf is not.
//
// Field numbers come from rabits/ha-ef-ble (https://github.com/rabits/ha-ef-ble),
// proto/{pr705,pd335_sys,mr521,utc_sys}.proto, Apache License 2.0,
// Copyright (c) rabits and the ha-ef-ble contributors. Modified: hand-written Swift codec.

import Foundation

enum EcoFlowProtobuf {
    /// Reads the top-level scalar fields of a message: varints as integers,
    /// 32-bit fields as floats (every 32-bit field EcoFlow sends here is a float),
    /// 64-bit fields as doubles. Nested messages and strings are skipped.
    /// Stops quietly at a truncated or malformed field and returns what it read.
    static func scalars(_ data: [UInt8]) -> [Int: Double] {
        var out: [Int: Double] = [:]
        var i = 0
        while i < data.count {
            guard let key = varint(data, &i) else { break }
            let field = Int(key >> 3)
            switch key & 7 {
            case 0:
                guard let v = varint(data, &i) else { return out }
                // int32 negatives are sent sign-extended to 64 bits.
                out[field] = Double(Int64(bitPattern: v))
            case 1:
                guard i + 8 <= data.count else { return out }
                var bits: UInt64 = 0
                for k in 0..<8 { bits |= UInt64(data[i + k]) << (8 * k) }
                out[field] = Double(bitPattern: bits)
                i += 8
            case 2:
                guard let n = varint(data, &i), i + Int(n) <= data.count else { return out }
                i += Int(n)
            case 5:
                guard i + 4 <= data.count else { return out }
                var bits: UInt32 = 0
                for k in 0..<4 { bits |= UInt32(data[i + k]) << (8 * k) }
                out[field] = Double(Float(bitPattern: bits))
                i += 4
            default:
                return out
            }
        }
        return out
    }

    static func varint(_ data: [UInt8], _ i: inout Int) -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while i < data.count, shift < 64 {
            let b = data[i]
            i += 1
            result |= UInt64(b & 0x7F) << shift
            if b & 0x80 == 0 { return result }
            shift += 7
        }
        return nil
    }

    static func encodeVarint(_ value: UInt64) -> [UInt8] {
        var v = value
        var out: [UInt8] = []
        repeat {
            var b = UInt8(v & 0x7F)
            v >>= 7
            if v != 0 { b |= 0x80 }
            out.append(b)
        } while v != 0
        return out
    }

    /// One varint field (bool, uint32...): tag, then value.
    static func field(_ number: Int, _ value: UInt64) -> [UInt8] {
        encodeVarint(UInt64(number) << 3) + encodeVarint(value)
    }
}
