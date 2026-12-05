// Anker SOLIX BLE building blocks: FF09 frames, fragments, TLV payloads,
// the manufacturer advertisement record, the session ciphers and the clock
// values the negotiation sends.
//
// Ported from flip-dots/SolixBLE (https://github.com/flip-dots/SolixBLE),
// MIT License, Copyright (c) 2026 Harvey Lelliott — SolixBLE/constructs.py,
// advertisement.py, const.py, protocols/outer.py and utilities.py.
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

// MARK: - Frames

/// One frame on the FF09 transport:
/// `FF 09 | length LE16 (whole frame) | pattern 3 B | command 2 B | payload | XOR of all bytes before it`.
struct AnkerFrame: Equatable {
    /// `03 <composer> <channel>`; the channel routes the frame (01 negotiation, 0F/11 session).
    var pattern: [UInt8]
    /// High nibble: 0x8000 fragmented, 0x4000 encrypted; low 12 bits: message type (replies add 0x800).
    var command: UInt16
    var payload: [UInt8]

    static let negotiationPattern: [UInt8] = [0x03, 0x00, 0x01]
    static let sessionPattern: [UInt8] = [0x03, 0x00, 0x0F]
    static let fragmentedFlag: UInt16 = 0x8000
    static let encryptedFlag: UInt16 = 0x4000
    static let negotiationChannel: UInt8 = 0x01
    static let sessionChannels: Set<UInt8> = [0x0F, 0x11]

    var fragmented: Bool { command & Self.fragmentedFlag != 0 }
    var encrypted: Bool { command & Self.encryptedFlag != 0 }
    var messageType: UInt16 { command & 0x0FFF }
    var channel: UInt8 { pattern.count == 3 ? pattern[2] : 0 }

    init(pattern: [UInt8], command: UInt16, payload: [UInt8]) {
        self.pattern = pattern
        self.command = command
        self.payload = payload
    }

    /// Parses one whole frame; nil if the magic, length or checksum is wrong.
    init?(bytes: [UInt8]) {
        guard bytes.count >= 10, bytes[0] == 0xFF, bytes[1] == 0x09,
              Int(bytes[2]) | Int(bytes[3]) << 8 == bytes.count,
              ankerXOR(bytes.dropLast()) == bytes[bytes.count - 1]
        else { return nil }
        pattern = Array(bytes[4..<7])
        command = UInt16(bytes[7]) << 8 | UInt16(bytes[8])
        payload = Array(bytes[9..<bytes.count - 1])
    }

    func encoded() -> [UInt8] {
        let length = 10 + payload.count
        var out: [UInt8] = [0xFF, 0x09, UInt8(length & 0xFF), UInt8(length >> 8)]
        out += pattern
        out += [UInt8(command >> 8), UInt8(command & 0xFF)]
        out += payload
        out.append(ankerXOR(out))
        return out
    }
}

func ankerXOR<S: Sequence>(_ bytes: S) -> UInt8 where S.Element == UInt8 {
    bytes.reduce(0, ^)
}

func ankerSum8<S: Sequence>(_ bytes: S) -> UInt8 where S.Element == UInt8 {
    bytes.reduce(0) { $0 &+ $1 }
}

/// Cuts a notification stream into whole frames. Notifications may hold part of
/// a frame or several frames; bytes that do not start a valid frame are dropped.
struct AnkerFrameStream {
    enum Kind {
        /// `FF 09`, length LE16 at offset 2, XOR checksum.
        case solix
        /// 757 / F1200: `09 FF`, length LE16 at offset 7, sum % 256 checksum.
        case powerHouse
    }

    let kind: Kind
    private var buffer: [UInt8] = []
    /// No real frame comes near this; a larger length means a corrupt header.
    private static let maxLength = 4096

    init(kind: Kind) { self.kind = kind }

    private var magic: [UInt8] { kind == .solix ? [0xFF, 0x09] : [0x09, 0xFF] }
    private var lengthOffset: Int { kind == .solix ? 2 : 7 }

    mutating func append(_ data: [UInt8]) -> [[UInt8]] {
        buffer += data
        var frames: [[UInt8]] = []
        while true {
            // Resynchronise on the magic bytes.
            guard let start = magicIndex() else {
                buffer = buffer.last == magic[0] ? [magic[0]] : []
                break
            }
            if start > 0 { buffer.removeFirst(start) }
            guard buffer.count >= lengthOffset + 2 else { break }
            let length = Int(buffer[lengthOffset]) | Int(buffer[lengthOffset + 1]) << 8
            if length < lengthOffset + 3 || length > Self.maxLength {
                buffer.removeFirst()
                continue
            }
            guard buffer.count >= length else { break }
            let frame = Array(buffer[0..<length])
            let body = frame.dropLast()
            let ok = kind == .solix ? ankerXOR(body) == frame[length - 1] : ankerSum8(body) == frame[length - 1]
            if ok {
                frames.append(frame)
                buffer.removeFirst(length)
            } else {
                buffer.removeFirst()
            }
        }
        return frames
    }

    private func magicIndex() -> Int? {
        guard buffer.count >= 2 else { return nil }
        for i in 0..<(buffer.count - 1) where buffer[i] == magic[0] && buffer[i + 1] == magic[1] {
            return i
        }
        return nil
    }
}

/// Joins fragmented payloads. A fragmented frame's payload starts with
/// `index << 4 | total` (counting from 1); fragments are joined before decryption.
struct AnkerFragments {
    private var parts: [[UInt8]: [[UInt8]]] = [:]

    /// Returns the whole payload once the last fragment is in, else nil.
    mutating func add(_ frame: AnkerFrame) -> [UInt8]? {
        guard let first = frame.payload.first else { return nil }
        let index = Int(first >> 4), total = Int(first & 0x0F)
        let key = frame.pattern + [UInt8(frame.command >> 8), UInt8(frame.command & 0xFF)]
        var list = parts[key] ?? []
        list.append(Array(frame.payload.dropFirst()))
        // Out of order: start again, as SolixBLE does.
        guard index == list.count else {
            parts[key] = nil
            return nil
        }
        guard total == list.count else {
            parts[key] = list
            return nil
        }
        parts[key] = nil
        return list.flatMap { $0 }
    }
}

// MARK: - TLV payloads

/// A decoded payload: an optional status byte (replies only; any first byte
/// below 0xA1, where tags start), then `tag | length | bytes` entries. The bytes
/// include the optional leading type byte, like SolixBLE's `value_legacy`.
struct AnkerParams: Equatable {
    var status: UInt8?
    var values: [UInt8: [UInt8]] = [:]

    init(status: UInt8? = nil, values: [UInt8: [UInt8]] = [:]) {
        self.status = status
        self.values = values
    }

    init(parsing bytes: [UInt8]) {
        var i = 0
        if let first = bytes.first, first < 0xA1 {
            status = first
            i = 1
        }
        while i + 2 <= bytes.count {
            let tag = bytes[i], length = Int(bytes[i + 1])
            guard i + 2 + length <= bytes.count else { break }
            values[tag] = Array(bytes[(i + 2)..<(i + 2 + length)])
            i += 2 + length
        }
    }

    subscript(tag: UInt8) -> [UInt8]? { values[tag] }

    /// Encodes entries in the given order; each value already holds its type byte if it has one.
    static func encode(_ items: [(UInt8, [UInt8])]) -> [UInt8] {
        var out: [UInt8] = []
        for (tag, value) in items {
            out += [tag, UInt8(value.count)] + value
        }
        return out
    }
}

// MARK: - Advertisement

/// The record Anker publishes under company ID 0xFFFF:
/// `version | MAC 6 | bind type | product type 2 | SKU (3 or 4 ASCII) | capability?`.
struct AnkerAdvertRecord: Equatable {
    static let companyID: UInt16 = 0xFFFF
    /// Capability bit: the device takes the encrypted (AES-GCM) negotiation.
    static let encryptedNegotiation: UInt8 = 0x04

    var version: UInt8
    var mac: [UInt8]
    var bindType: UInt8
    var productType: UInt16
    var sku: String
    var capability: UInt8?

    /// `data` is the record without the company ID.
    init?(_ data: [UInt8]) {
        guard let version = data.first else { return nil }
        let skuLength: Int
        switch version {
        case 1: skuLength = 3
        case 2: skuLength = 4
        default: return nil
        }
        let end = 10 + skuLength
        guard data.count >= end else { return nil }
        let skuBytes = Array(data[10..<end])
        guard skuBytes.allSatisfy({ $0 < 0x80 }) else { return nil }
        self.version = version
        mac = Array(data[1..<7])
        bindType = data[7]
        productType = UInt16(data[8]) << 8 | UInt16(data[9])
        // Padded string: trailing NULs are padding.
        sku = String(decoding: skuBytes.prefix { $0 != 0 }, as: UTF8.self)
        capability = data.count > end ? data[end] : nil
    }

    /// The record in CoreBluetooth manufacturer data (company ID first, little-endian).
    init?(manufacturerData: [UInt8]?) {
        guard let m = manufacturerData, m.count > 2, m[0] == 0xFF, m[1] == 0xFF else { return nil }
        self.init(Array(m.dropFirst(2)))
    }
}

// MARK: - Ciphers

enum AnkerCipher {
    /// Static AES-GCM key, nonce and AAD of the encrypted negotiation before ECDH (const.py).
    static let staticKey: [UInt8] = ankerHex("b8ff7422955d4eb6d554a2c470280559")
    static let staticNonce: [UInt8] = ankerHex("6ba3e3f2f3a60f2971ce5d1f")
    static let aad: [UInt8] = ankerHex("3322110077665544bbaa9988ffeeddcc")

    static func cbcEncrypt(key: [UInt8], iv: [UInt8], _ plain: [UInt8]) throws -> [UInt8] {
        let pad = 16 - plain.count % 16
        return try AESCBC.encrypt(key: key, iv: iv, data: plain + [UInt8](repeating: UInt8(pad), count: pad))
    }

    static func cbcDecrypt(key: [UInt8], iv: [UInt8], _ cipher: [UInt8]) throws -> [UInt8] {
        let plain = try AESCBC.decrypt(key: key, iv: iv, data: cipher)
        guard let pad = plain.last, pad >= 1, pad <= 16, Int(pad) <= plain.count,
              plain.suffix(Int(pad)).allSatisfy({ $0 == pad })
        else { throw EncryptionError("bad PKCS#7 padding") }
        return Array(plain.dropLast(Int(pad)))
    }

    /// AES-GCM; the 16-byte tag follows the cipher text.
    static func gcmSeal(key: [UInt8], nonce: [UInt8], _ plain: [UInt8]) throws -> [UInt8] {
        let box = try AES.GCM.seal(plain, using: SymmetricKey(data: key),
                                   nonce: try AES.GCM.Nonce(data: nonce), authenticating: aad)
        return Array(box.ciphertext) + Array(box.tag)
    }

    /// SolixBLE decrypts anyway when the tag fails; we drop such frames instead,
    /// because the XOR checksum already passed, so a bad tag means a wrong key.
    static func gcmOpen(key: [UInt8], nonce: [UInt8], _ sealed: [UInt8]) throws -> [UInt8] {
        guard sealed.count >= 16 else { throw EncryptionError("GCM payload too short") }
        let box = try AES.GCM.SealedBox(nonce: try AES.GCM.Nonce(data: nonce),
                                        ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
        return Array(try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: aad))
    }
}

// MARK: - Clock values sent during negotiation

enum AnkerClock {
    /// Unix time, 4 bytes little-endian.
    static func timestamp(_ now: Date) -> [UInt8] {
        let t = UInt32(truncatingIfNeeded: Int64(now.timeIntervalSince1970))
        return [UInt8(t & 0xFF), UInt8(t >> 8 & 0xFF), UInt8(t >> 16 & 0xFF), UInt8(t >> 24)]
    }

    /// UTC offset as int32 LE seconds *west* (POSIX sign), so east of UTC is negative.
    static func secondsWest(_ zone: TimeZone, at now: Date) -> [UInt8] {
        let west = UInt32(bitPattern: Int32(-zone.secondsFromGMT(for: now)))
        return [UInt8(west & 0xFF), UInt8(west >> 8 & 0xFF), UInt8(west >> 16 & 0xFF), UInt8(west >> 24)]
    }

    /// The POSIX TZ string (e.g. `EST5EDT,M3.2.0,M11.1.0`): the footer of the
    /// zone's TZif file, as SolixBLE reads it from tzdata; else a fixed-offset form.
    static func posixString(_ zone: TimeZone, at now: Date) -> String {
        for dir in ["/usr/share/zoneinfo/", "/var/db/timezone/zoneinfo/"] {
            if let data = FileManager.default.contents(atPath: dir + zone.identifier),
               let footer = tzifFooter(Array(data)) {
                return footer
            }
        }
        let west = -zone.secondsFromGMT(for: now)
        let h = abs(west) / 3600, m = abs(west) % 3600 / 60
        return "UTC" + (west < 0 ? "-" : "") + "\(h)" + (m > 0 ? String(format: ":%02d", m) : "")
    }

    /// TZif v2+ files end with `\n<POSIX TZ>\n`.
    static func tzifFooter(_ data: [UInt8]) -> String? {
        guard data.starts(with: Array("TZif".utf8)), data.last == 0x0A else { return nil }
        let body = data.dropLast()
        guard let start = body.lastIndex(of: 0x0A) else { return nil }
        let footer = body[(start + 1)...]
        guard !footer.isEmpty, footer.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) else { return nil }
        return String(decoding: footer, as: UTF8.self)
    }
}

/// Hex string to bytes (constants only; traps on bad input).
func ankerHex(_ s: String) -> [UInt8] {
    var out: [UInt8] = []
    var i = s.startIndex
    while i < s.endIndex {
        let j = s.index(i, offsetBy: 2)
        out.append(UInt8(s[i..<j], radix: 16)!)
        i = j
    }
    return out
}
