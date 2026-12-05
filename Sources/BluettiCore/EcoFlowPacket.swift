// EcoFlow BLE framing: checksums, the inner 0xAA packet and the outer
// 0x5A5A frame, plus the reassemblers for each encrypt_type.
//
// Ported from rabits/ha-ef-ble (https://github.com/rabits/ha-ef-ble),
// custom_components/ef_ble/eflib/{crc,packet,encpacket,frame_assembler}.py,
// Apache License 2.0, Copyright (c) rabits and the ha-ef-ble contributors.
// Modified: rewritten in Swift, without the V4 packet format (not used by the
// portable stations supported here). Cross-checked with arselzer/ecoflow-bluetooth
// (MIT, Copyright (c) 2026 arselzer), docs/reverse-engineering-notes.md.

import Foundation

// MARK: - Checksums

enum EcoFlowCRC {
    /// CRC-8/SMBUS: poly 0x07, init 0, no reflection. Covers the first 4 header bytes.
    static func crc8<C: Collection>(_ bytes: C) -> UInt8 where C.Element == UInt8 {
        var crc: UInt8 = 0
        for b in bytes {
            crc ^= b
            for _ in 0..<8 { crc = crc & 0x80 != 0 ? (crc << 1) ^ 0x07 : crc << 1 }
        }
        return crc
    }

    /// CRC-16/ARC: poly 0x8005 reflected (0xA001), init 0. Unlike Bluetti's MODBUS CRC, init is 0.
    static func crc16<C: Collection>(_ bytes: C) -> UInt16 where C.Element == UInt8 {
        var crc: UInt16 = 0
        for b in bytes {
            crc ^= UInt16(b)
            for _ in 0..<8 { crc = crc & 1 != 0 ? (crc >> 1) ^ 0xA001 : crc >> 1 }
        }
        return crc
    }
}

// MARK: - Inner packet

/// The inner packet ("V2/V3/V19"):
/// `AA ver lenLE16 crc8 0D seq(4) 00 00 src dst [dsrc ddst] cmdSet cmdId payload crc16LE`.
/// dsrc/ddst exist only for version 3 and up. Version 0x13 ("V19", gen3 telemetry)
/// XORs the payload with seq[0].
struct EcoFlowPacket: Equatable {
    var src: UInt8
    var dst: UInt8
    var cmdSet: UInt8
    var cmdID: UInt8
    var payload: [UInt8] = []
    var dsrc: UInt8 = 1
    var ddst: UInt8 = 1
    var version: UInt8 = 3
    var seq: [UInt8] = [0, 0, 0, 0]

    enum ParseError: Error, Equatable {
        case badPrefix, tooShort, badHeaderCRC, badCRC
    }

    func bytes() -> [UInt8] {
        var out: [UInt8] = [0xAA, version, UInt8(payload.count & 0xFF), UInt8(payload.count >> 8)]
        out.append(EcoFlowCRC.crc8(out))
        out.append(0x0D) // product byte, always 0x0D from the app side
        out += seq
        out += [0, 0]
        out += [src, dst]
        if version >= 3 { out += [dsrc, ddst] }
        out += [cmdSet, cmdID]
        out += payload
        let crc = EcoFlowCRC.crc16(out)
        out += [UInt8(crc & 0xFF), UInt8(crc >> 8)]
        return out
    }

    /// Parses one whole packet. `xorPayload` undoes the seq[0] XOR the gen3 and
    /// Delta 2 / Delta Pro stations apply to telemetry.
    static func parse(_ data: [UInt8], xorPayload: Bool) throws -> EcoFlowPacket {
        guard data.first == 0xAA else { throw ParseError.badPrefix }
        guard data.count >= 5 else { throw ParseError.tooShort }
        let versionByte = data[1]
        let version = versionByte & 0x0F
        // "Sentinel" frames (0x13) are not CRC16-checked by the reference.
        let sentinel = versionByte & 0x10 != 0
        if (version == 2 && data.count < 18) || (version >= 3 && data.count < 20) { throw ParseError.tooShort }
        let length = Int(data[2]) | Int(data[3]) << 8
        if !sentinel && Array(data.suffix(2)) != [0xBB, 0xBB] {
            let crc = UInt16(data[data.count - 2]) | UInt16(data[data.count - 1]) << 8
            guard EcoFlowCRC.crc16(data.dropLast(2)) == crc else { throw ParseError.badCRC }
        }
        guard EcoFlowCRC.crc8(data[0..<4]) == data[4] else { throw ParseError.badHeaderCRC }
        let seq = Array(data[6..<10])
        var packet = EcoFlowPacket(src: data[12], dst: data[13], cmdSet: 0, cmdID: 0, version: versionByte, seq: seq)
        let start: Int
        if version == 2 {
            packet.dsrc = 0
            packet.ddst = 0
            packet.cmdSet = data[14]
            packet.cmdID = data[15]
            start = 16
        } else {
            packet.dsrc = data[14]
            packet.ddst = data[15]
            packet.cmdSet = data[16]
            packet.cmdID = data[17]
            start = 18
        }
        if length > 0 {
            var payload = Array(data[min(start, data.count)..<min(start + length, data.count)])
            // ha-ef-ble XORs every packet of these models; arselzer found that plain
            // V3 packets (the 0x35 auth replies) are not XORed, so only V2 and 0x13 are.
            if xorPayload && seq[0] != 0 && versionByte != 0x03 {
                payload = payload.map { $0 ^ seq[0] }
            }
            if sentinel && Array(payload.suffix(2)) == [0xBB, 0xBB] { payload.removeLast(2) }
            packet.payload = payload
        }
        return packet
    }

    /// Length of the whole packet starting at `header` (needs 5 bytes), as the
    /// plain-text reassembler counts it.
    static func frameLength(header: ArraySlice<UInt8>) -> Int {
        let h = Array(header)
        let length = Int(h[2]) | Int(h[3]) << 8
        // 5-byte header + addressing/command block + payload + CRC16
        return 5 + ((h[1] & 0x0F) >= 3 ? 15 : 13) + length
    }
}

// MARK: - Outer 0x5A5A frame (encrypt_type 7)

/// `5A 5A type<<4 01 lenLE16 payload crc16LE`, where len counts payload + CRC.
enum EcoFlowFrame {
    static let commandType: UInt8 = 0 // plain handshake frames
    static let protocolType: UInt8 = 1 // AES-encrypted inner packets

    static func encode(type: UInt8, payload: [UInt8]) -> [UInt8] {
        let length = payload.count + 2
        var out: [UInt8] = [0x5A, 0x5A, type << 4, 0x01, UInt8(length & 0xFF), UInt8(length >> 8)]
        out += payload
        let crc = EcoFlowCRC.crc16(out)
        out += [UInt8(crc & 0xFF), UInt8(crc >> 8)]
        return out
    }
}

/// Finds whole 0x5A5A frames in a stream of notifications. Frames may be split
/// across notifications or several may arrive in one (ha-ef-ble issue #569).
struct EcoFlowFrameReader {
    private var buffer: [UInt8] = []

    /// Returns (frame type, payload) for every complete frame with a valid CRC.
    mutating func feed(_ data: [UInt8]) -> [(type: UInt8, payload: [UInt8])] {
        var d = buffer + data
        buffer = []
        var frames: [(type: UInt8, payload: [UInt8])] = []
        while !d.isEmpty {
            guard let start = Self.prefix(in: d, from: 0) else { d = []; break }
            if start > 0 { d.removeFirst(start) }
            if d.count < 8 { break }
            let length = Int(d[4]) | Int(d[5]) << 8
            // An absurd length means a false prefix inside other data.
            if length > 10_000 { d.removeFirst(2); continue }
            let end = 6 + length
            if end > d.count {
                // Incomplete, or a false prefix: if another prefix follows, try it instead.
                if let next = Self.prefix(in: d, from: 2) { d.removeFirst(next); continue }
                break
            }
            let payload = Array(d[6..<(end - 2)])
            let crc = UInt16(d[end - 2]) | UInt16(d[end - 1]) << 8
            if EcoFlowCRC.crc16(d[0..<6] + payload) != crc { d.removeFirst(2); continue }
            frames.append((d[2] >> 4, payload))
            d.removeFirst(end)
        }
        buffer = d
        return frames
    }

    private static func prefix(in d: [UInt8], from: Int) -> Int? {
        var i = from
        while i + 1 < d.count {
            if d[i] == 0x5A && d[i + 1] == 0x5A { return i }
            i += 1
        }
        return nil
    }
}

// MARK: - Reassemblers for encrypt_type 0 and 1

/// Finds whole inner packets in plain (type 0) or header-plain, body-encrypted
/// (type 1) streams. Type 1 keeps the 5-byte header in clear and encrypts the
/// rest with AES-CBC and zero padding.
struct EcoFlowPacketReader {
    /// nil for encrypt_type 0.
    var cipher: EcoFlowCipher?
    private var buffer: [UInt8] = []

    init(cipher: EcoFlowCipher?) { self.cipher = cipher }

    /// Returns raw (decrypted) inner packets.
    mutating func feed(_ data: [UInt8]) -> [[UInt8]] {
        var d = buffer + data
        buffer = []
        var packets: [[UInt8]] = []
        while !d.isEmpty {
            guard let start = d.firstIndex(of: 0xAA) else { d = []; break }
            if start > 0 { d.removeFirst(start) }
            if d.count < 5 { break }
            if EcoFlowCRC.crc8(d[0..<4]) != d[4] { d.removeFirst(); continue }
            if let cipher {
                let length = Int(d[2]) | Int(d[3]) << 8
                // Bytes after the header that are not payload: 13-byte command
                // block + CRC16 for V3 and V19, 11 + CRC16 for V2 (as the reference counts).
                let overhead = d[1] >= 3 ? 15 : 13
                let inner = overhead + length
                let total = 5 + (inner + 15) / 16 * 16
                if d.count < total { break }
                let header = Array(d[0..<5])
                let plain = (try? cipher.decryptRaw(Array(d[5..<total]))) ?? []
                d.removeFirst(total)
                packets.append(header + plain.prefix(inner))
            } else {
                let total = EcoFlowPacket.frameLength(header: d[0..<5])
                if d.count < total { break }
                packets.append(Array(d[0..<total]))
                d.removeFirst(total)
            }
        }
        buffer = d
        return packets
    }
}
