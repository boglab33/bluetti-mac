// AES-CBC without padding (FIPS-197 block cipher, NIST SP 800-38A CBC mode).
// Used by the BLE encryption handshake (Encryption.swift). Neither CryptoKit nor
// swift-crypto's Crypto module offers CBC, so the cipher is implemented here.
//
// The implementation uses lookup tables and is not constant-time. That is
// acceptable here: an attacker would have to be within BLE range, and the
// handshake keys are public anyway.
import Foundation

public struct EncryptionError: Error, LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

enum AESCBC {
    /// Encrypts `data` (a multiple of 16 bytes) with a 16, 24 or 32 byte key.
    static func encrypt(key: [UInt8], iv: [UInt8], data: [UInt8]) throws -> [UInt8] {
        let roundKeys = try check(key: key, iv: iv, data: data)
        var out: [UInt8] = []
        out.reserveCapacity(data.count)
        var block = iv
        for start in stride(from: 0, to: data.count, by: 16) {
            for i in 0..<16 { block[i] ^= data[start + i] }
            encryptBlock(&block, roundKeys)
            out += block
        }
        return out
    }

    /// Decrypts `data` (a multiple of 16 bytes) with a 16, 24 or 32 byte key.
    static func decrypt(key: [UInt8], iv: [UInt8], data: [UInt8]) throws -> [UInt8] {
        let roundKeys = try check(key: key, iv: iv, data: data)
        var out: [UInt8] = []
        out.reserveCapacity(data.count)
        var previous = iv
        for start in stride(from: 0, to: data.count, by: 16) {
            let cipher = Array(data[start..<start + 16])
            var block = cipher
            decryptBlock(&block, roundKeys)
            for i in 0..<16 { block[i] ^= previous[i] }
            out += block
            previous = cipher
        }
        return out
    }

    private static func check(key: [UInt8], iv: [UInt8], data: [UInt8]) throws -> [UInt8] {
        guard [16, 24, 32].contains(key.count) else { throw EncryptionError("AES key must be 16, 24 or 32 bytes") }
        guard iv.count == 16 else { throw EncryptionError("AES IV must be 16 bytes") }
        guard data.count % 16 == 0 else { throw EncryptionError("encrypted data is not a multiple of 16 bytes") }
        return expandKey(key)
    }

    // MARK: - Block cipher

    /// S-box and inverse S-box, computed once from the GF(2^8) inverse and the affine map.
    private static let sbox: [UInt8] = {
        var box = [UInt8](repeating: 0, count: 256)
        for x in 0..<256 {
            var inverse: UInt8 = 0
            if x != 0 {
                for y in 1..<256 where mul(UInt8(x), UInt8(y)) == 1 { inverse = UInt8(y); break }
            }
            var s = inverse
            for shift in 1...4 { s ^= (inverse << shift) | (inverse >> (8 - shift)) }
            box[x] = s ^ 0x63
        }
        return box
    }()

    private static let inverseSbox: [UInt8] = {
        var box = [UInt8](repeating: 0, count: 256)
        for (i, s) in sbox.enumerated() { box[Int(s)] = UInt8(i) }
        return box
    }()

    private static func xtime(_ a: UInt8) -> UInt8 {
        (a << 1) ^ (a & 0x80 != 0 ? 0x1b : 0)
    }

    private static func mul(_ a: UInt8, _ b: UInt8) -> UInt8 {
        var a = a, b = b, product: UInt8 = 0
        while b != 0 {
            if b & 1 != 0 { product ^= a }
            a = xtime(a)
            b >>= 1
        }
        return product
    }

    /// Round keys, 16 bytes per round, (rounds + 1) * 16 bytes in total.
    private static func expandKey(_ key: [UInt8]) -> [UInt8] {
        let nk = key.count / 4
        let total = 16 * (nk + 7)
        var w = key
        w.reserveCapacity(total)
        var rcon: UInt8 = 1
        var word = nk
        while w.count < total {
            var t = Array(w[(w.count - 4)...])
            if word % nk == 0 {
                t = [sbox[Int(t[1])] ^ rcon, sbox[Int(t[2])], sbox[Int(t[3])], sbox[Int(t[0])]]
                rcon = xtime(rcon)
            } else if nk > 6 && word % nk == 4 {
                t = t.map { sbox[Int($0)] }
            }
            for j in 0..<4 { w.append(w[w.count - 4 * nk] ^ t[j]) }
            word += 1
        }
        return w
    }

    private static func addRoundKey(_ s: inout [UInt8], _ roundKeys: [UInt8], _ round: Int) {
        for i in 0..<16 { s[i] ^= roundKeys[16 * round + i] }
    }

    /// State byte i is row i % 4, column i / 4; row r rotates left by r.
    private static func shiftRows(_ s: inout [UInt8], inverse: Bool) {
        let old = s
        for r in 1..<4 {
            for c in 0..<4 {
                let from = inverse ? (c - r + 4) % 4 : (c + r) % 4
                s[r + 4 * c] = old[r + 4 * from]
            }
        }
    }

    private static func mixColumns(_ s: inout [UInt8]) {
        for c in 0..<4 {
            let a0 = s[4 * c], a1 = s[4 * c + 1], a2 = s[4 * c + 2], a3 = s[4 * c + 3]
            s[4 * c] = xtime(a0) ^ (xtime(a1) ^ a1) ^ a2 ^ a3
            s[4 * c + 1] = a0 ^ xtime(a1) ^ (xtime(a2) ^ a2) ^ a3
            s[4 * c + 2] = a0 ^ a1 ^ xtime(a2) ^ (xtime(a3) ^ a3)
            s[4 * c + 3] = (xtime(a0) ^ a0) ^ a1 ^ a2 ^ xtime(a3)
        }
    }

    private static func inverseMixColumns(_ s: inout [UInt8]) {
        for c in 0..<4 {
            let a0 = s[4 * c], a1 = s[4 * c + 1], a2 = s[4 * c + 2], a3 = s[4 * c + 3]
            s[4 * c] = mul(a0, 14) ^ mul(a1, 11) ^ mul(a2, 13) ^ mul(a3, 9)
            s[4 * c + 1] = mul(a0, 9) ^ mul(a1, 14) ^ mul(a2, 11) ^ mul(a3, 13)
            s[4 * c + 2] = mul(a0, 13) ^ mul(a1, 9) ^ mul(a2, 14) ^ mul(a3, 11)
            s[4 * c + 3] = mul(a0, 11) ^ mul(a1, 13) ^ mul(a2, 9) ^ mul(a3, 14)
        }
    }

    private static func encryptBlock(_ s: inout [UInt8], _ roundKeys: [UInt8]) {
        let rounds = roundKeys.count / 16 - 1
        addRoundKey(&s, roundKeys, 0)
        for round in 1...rounds {
            for i in 0..<16 { s[i] = sbox[Int(s[i])] }
            shiftRows(&s, inverse: false)
            if round != rounds { mixColumns(&s) }
            addRoundKey(&s, roundKeys, round)
        }
    }

    private static func decryptBlock(_ s: inout [UInt8], _ roundKeys: [UInt8]) {
        let rounds = roundKeys.count / 16 - 1
        addRoundKey(&s, roundKeys, rounds)
        for round in stride(from: rounds - 1, through: 0, by: -1) {
            shiftRows(&s, inverse: true)
            for i in 0..<16 { s[i] = inverseSbox[Int(s[i])] }
            addRoundKey(&s, roundKeys, round)
            if round != 0 { inverseMixColumns(&s) }
        }
    }
}
