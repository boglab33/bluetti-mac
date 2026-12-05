// Jackery Explorer BLE codec: advertisement decoding, key derivation and
// request/response framing (RC4 and AES-128-CBC variants).
//
// Ported from:
// - charlieh0tel/jackerymon (crates/jackerymon/src/advertisement.rs, frame.rs,
//   cipher.rs; docs/protocol.md), dual-licensed MIT OR Apache-2.0,
//   Copyright (c) 2026 Christopher Hoover. Used here under the MIT licence.
//   Modified: rewritten in Swift, AES variant added.
// - porcupin26/private_jack (custom_components/private_jack/lib/key_derivation.py,
//   crypto.py), MIT licence, Copyright (c) 2026 Porcupin.
//
// Both MIT notices:
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

import Foundation

// MARK: - RC4

/// RC4, restarted for every packet as the Jackery app does. Any non-empty key length.
func jackeryRC4(_ data: [UInt8], key: [UInt8]) -> [UInt8] {
    precondition(!key.isEmpty, "RC4 key must not be empty")
    var s = [UInt8](0...255)
    var j: UInt8 = 0
    for i in 0..<256 {
        j = j &+ s[i] &+ key[i % key.count]
        s.swapAt(i, Int(j))
    }
    var i: UInt8 = 0
    j = 0
    return data.map { byte in
        i = i &+ 1
        j = j &+ s[Int(i)]
        s.swapAt(Int(i), Int(j))
        return byte ^ s[Int(s[Int(i)] &+ s[Int(j)])]
    }
}

/// CRC-16/MODBUS as it appears on the wire: low byte first.
func jackeryCRC(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
    let c = crc16(bytes)
    return [UInt8(c & 0xff), UInt8(c >> 8)]
}

// MARK: - Advertisement

/// What a Jackery power station advertises (jackerymon advertisement.rs).
struct JackeryAdvertisement: Equatable {
    var serial: String
    /// Product model code; picks the codec and the model name.
    var modelCode: Int
    /// Six-byte unit id; part of the derived Bluetooth key.
    var guid: [UInt8]
    /// Only the 14-byte encrypted variant carries it.
    var battery: Int?
    /// Bind/reset counter.
    var bindCounter: Int

    /// Manufacturer-data company-ID low byte for power stations; accessories use others.
    static let deviceCategory: UInt8 = 2
    static let keySuffix = "LYx*G!6u9#"

    /// `manufacturerData` as CoreBluetooth gives it: company ID little-endian first.
    /// The ID's low byte is the category, its high byte the serial's first character.
    static func decode(manufacturerData: [UInt8], serviceData: [UInt8]) -> JackeryAdvertisement? {
        guard manufacturerData.count >= 2, manufacturerData[0] == deviceCategory else { return nil }
        let serialBytes = manufacturerData.dropFirst()
        // Serials are decimal digits; jackerymon requires at least 8.
        guard serialBytes.count >= 8, serialBytes.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
              let serial = String(bytes: serialBytes, encoding: .ascii) else { return nil }

        let plain: [UInt8]
        switch serviceData.count {
        case 14: plain = jackeryRC4(serviceData, key: advertisementKey(serial: serial))
        case 13: plain = serviceData  // older units send it in the clear, without battery
        default: return nil
        }
        let checked = plain.dropLast(2)
        guard jackeryCRC(checked) == Array(plain.suffix(2)) else { return nil }
        let mask = checked.last!
        let body = checked.dropLast().map { $0 ^ mask }
        // model (BE16), GUID (6), [battery (1)], bind counter (BE16)
        return JackeryAdvertisement(
            serial: serial,
            modelCode: Int(body[0]) << 8 | Int(body[1]),
            guid: Array(body[2..<8]),
            battery: serviceData.count == 14 ? Int(body[8]) : nil,
            bindCounter: Int(body[body.count - 2]) << 8 | Int(body[body.count - 1]))
    }

    /// RC4 key of the 14-byte service data: SN[:3] + SN[-5:] + fixed suffix.
    static func advertisementKey(serial: String) -> [UInt8] {
        Array((serial.prefix(3) + serial.suffix(5) + keySuffix).utf8)
    }
}

/// The GATT key private_jack derives from the advertisement:
/// SN[-6:] + GUID + "6*SY1c5B9@" (the app base64-encodes it; these are the raw bytes).
/// Works on the units private_jack was tested on; newer firmware takes a per-device
/// key from Jackery's cloud instead.
func jackeryDerivedKey(serial: String, guid: [UInt8]) -> [UInt8] {
    Array(serial.suffix(6).utf8) + guid + Array("6*SY1c5B9@".utf8)
}

// MARK: - Frames

/// Which packet cipher a model uses.
enum JackeryCipher: Equatable {
    /// XOR mask byte + CRC, then RC4 (most portables).
    case rc4
    /// Random suffix byte + CRC, PKCS#7, AES-128-CBC with IV = key (codes 20 and 21).
    case aes
}

/// One decoded inner frame: `DF EC | flags | action | type | len | [page idx, count] | body`.
struct JackeryFrame: Equatable {
    /// Low 7 bits of the flags byte; 0 is success.
    var resultCode: UInt8
    var action: UInt8
    var messageType: UInt8
    /// 1-based page index and page count for paginated responses.
    var page: UInt16?
    var pageCount: UInt16?
    var body: [UInt8]
}

enum JackeryCodec {
    static let magic: [UInt8] = [0xdf, 0xec]
    static let paginatedFlag: UInt8 = 0x80

    /// Inner request bytes: `DF EC 00 action type len body`.
    static func inner(action: UInt8, messageType: UInt8, body: [UInt8]) -> [UInt8] {
        magic + [0, action, messageType, UInt8(body.count)] + body
    }

    /// Encrypts one request. `random` is the mask (RC4) or suffix (AES) byte; must not be 0.
    static func encode(action: UInt8, messageType: UInt8, body: [UInt8], key: [UInt8],
                       cipher: JackeryCipher, random: UInt8) -> [UInt8] {
        let plain = inner(action: action, messageType: messageType, body: body)
        switch cipher {
        case .rc4:
            let wrapped = plain.map { $0 ^ random } + [random]
            return jackeryRC4(wrapped + jackeryCRC(wrapped[...]), key: key)
        case .aes:
            let data = plain + [random]
            var padded = data + jackeryCRC(data[...])
            let pad = 16 - padded.count % 16
            padded += [UInt8](repeating: UInt8(pad), count: pad)
            let k = aesKey(key)
            return (try? AESCBC.encrypt(key: k, iv: k, data: padded)) ?? []
        }
    }

    /// private_jack truncates or zero-pads the key to 16 bytes and uses it as the IV too.
    static func aesKey(_ key: [UInt8]) -> [UInt8] {
        Array((key + [UInt8](repeating: 0, count: 16)).prefix(16))
    }

    enum Outcome: Equatable {
        /// A whole packet decoded; it occupied `length` bytes of the buffer.
        case frame(JackeryFrame, length: Int)
        case needMore
        /// Wrong key, wrong cipher or corrupt bytes.
        case invalid
    }

    /// Decodes the packet at the start of `buffer` (packets start on a notification boundary).
    static func decode(_ buffer: [UInt8], key: [UInt8], cipher: JackeryCipher) -> Outcome {
        switch cipher {
        case .rc4: return decodeRC4(buffer, key: key)
        case .aes: return decodeAES(buffer, key: key)
        }
    }

    private static func headerLength(flags: UInt8) -> Int {
        flags & paginatedFlag != 0 ? 10 : 6
    }

    private static func decodeRC4(_ buffer: [UInt8], key: [UInt8]) -> Outcome {
        guard buffer.count >= 6 else { return .needMore }
        let wrapped = jackeryRC4(buffer, key: key)
        // The first byte must be DF, so it reveals the mask before the trailer arrives.
        let mask = wrapped[0] ^ magic[0]
        guard wrapped[1] ^ mask == magic[1] else { return .invalid }
        let flags = wrapped[2] ^ mask
        let length = headerLength(flags: flags) + Int(wrapped[5] ^ mask) + 3
        guard wrapped.count >= length else { return .needMore }
        let checked = wrapped[..<(length - 2)]
        guard checked.last == mask, jackeryCRC(checked) == Array(wrapped[(length - 2)..<length]) else {
            return .invalid
        }
        let frame = checked.dropLast().map { $0 ^ mask }
        return .frame(parse(frame), length: length)
    }

    private static func decodeAES(_ buffer: [UInt8], key: [UInt8]) -> Outcome {
        guard buffer.count >= 16 else { return .needMore }
        let k = aesKey(key)
        guard let first = try? AESCBC.decrypt(key: k, iv: k, data: Array(buffer[..<16])) else { return .invalid }
        guard Array(first[..<2]) == magic else { return .invalid }
        // header + body + suffix byte + CRC, then PKCS#7 always adds 1...16 bytes.
        let plainLength = headerLength(flags: first[2]) + Int(first[5]) + 3
        let length = (plainLength / 16 + 1) * 16
        guard buffer.count >= length else { return .needMore }
        guard let plain = try? AESCBC.decrypt(key: k, iv: k, data: Array(buffer[..<length])),
              Int(plain[length - 1]) == length - plainLength else { return .invalid }
        let checked = plain[..<(plainLength - 2)]
        guard jackeryCRC(checked) == Array(plain[(plainLength - 2)..<plainLength]) else { return .invalid }
        return .frame(parse(Array(checked.dropLast())), length: length)
    }

    /// `frame` is the clear inner frame, from DF EC to the end of the body.
    private static func parse(_ frame: [UInt8]) -> JackeryFrame {
        let paginated = frame[2] & paginatedFlag != 0
        let header = headerLength(flags: frame[2])
        return JackeryFrame(
            resultCode: frame[2] & 0x7f,
            action: frame[3],
            messageType: frame[4],
            page: paginated ? UInt16(frame[6]) << 8 | UInt16(frame[7]) : nil,
            pageCount: paginated ? UInt16(frame[8]) << 8 | UInt16(frame[9]) : nil,
            body: Array(frame[header...]))
    }
}
