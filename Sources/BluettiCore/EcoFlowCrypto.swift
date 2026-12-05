// EcoFlow BLE session crypto: AES-128-CBC with a fixed IV per frame, keys from
// the serial number (encrypt_type 1) or from secp160r1 ECDH plus the key table
// (encrypt_type 7), and the user-ID sign-in hash.
//
// Ported from rabits/ha-ef-ble (https://github.com/rabits/ha-ef-ble),
// custom_components/ef_ble/eflib/{encryption,connection}.py, Apache License 2.0,
// Copyright (c) rabits and the ha-ef-ble contributors. Modified: rewritten in Swift.

import Foundation

/// AES-128-CBC as EcoFlow uses it: every frame starts a fresh CBC with the same IV.
struct EcoFlowCipher: Equatable {
    enum Padding { case zero, pkcs7 }

    var key: [UInt8]
    var iv: [UInt8]
    var padding: Padding

    func encrypt(_ plain: [UInt8]) throws -> [UInt8] {
        var data = plain
        switch padding {
        case .zero:
            data += [UInt8](repeating: 0, count: (16 - data.count % 16) % 16)
        case .pkcs7:
            let n = 16 - data.count % 16
            data += [UInt8](repeating: UInt8(n), count: n)
        }
        return try AESCBC.encrypt(key: key, iv: iv, data: data)
    }

    /// Decrypts whole blocks only (the firmware drops a trailing partial block)
    /// and strips PKCS#7 padding when it is valid; type 1 keeps the zero padding.
    func decrypt(_ cipherText: [UInt8]) throws -> [UInt8] {
        let aligned = cipherText.count - cipherText.count % 16
        if aligned == 0 { return cipherText }
        let plain = try AESCBC.decrypt(key: key, iv: iv, data: Array(cipherText.prefix(aligned)))
        guard padding == .pkcs7, let n = plain.last, n >= 1, n <= 16, Int(n) <= plain.count,
              plain.suffix(Int(n)).allSatisfy({ $0 == n }) else { return plain }
        return Array(plain.dropLast(Int(n)))
    }

    /// Decrypts without touching padding (type 1 frames are block-sized already).
    func decryptRaw(_ cipherText: [UInt8]) throws -> [UInt8] {
        try AESCBC.decrypt(key: key, iv: iv, data: cipherText)
    }
}

enum EcoFlowCrypto {
    /// encrypt_type 1: key = MD5(SN), IV = MD5(reversed SN), zero padding.
    static func type1Cipher(serial: String) -> EcoFlowCipher {
        EcoFlowCipher(key: BluettiCrypto.md5(Array(serial.utf8)),
                      iv: BluettiCrypto.md5(Array(String(serial.reversed()).utf8)),
                      padding: .zero)
    }

    /// encrypt_type 7, first stage: key = shared[0..<16], IV = MD5(shared) (all 20 bytes).
    static func type7TempCipher(sharedSecret: [UInt8]) -> EcoFlowCipher {
        EcoFlowCipher(key: Array(sharedSecret.prefix(16)), iv: BluettiCrypto.md5(sharedSecret), padding: .pkcs7)
    }

    /// encrypt_type 7, session key: MD5(16 table bytes at a seed-chosen position ‖ srand).
    static func sessionKey(seed: [UInt8], srand: [UInt8]) throws -> [UInt8] {
        guard seed.count >= 2, srand.count >= 16 else { throw DriverError("EcoFlow key data too short") }
        let pos = Int(seed[0]) * 0x10 + Int((seed[1] &- 1) & 0xFF) * 0x100
        let table = EcoFlowKeyData.table
        guard pos + 16 <= table.count else { throw DriverError("EcoFlow key seed out of range") }
        return BluettiCrypto.md5(Array(table[pos..<(pos + 16)]) + srand.prefix(16))
    }

    /// The sign-in payload: ASCII upper-case hex of MD5(userID + SN), 32 bytes.
    static func authPayload(userID: String, serial: String) -> [UInt8] {
        let digest = BluettiCrypto.md5(Array((userID + serial).utf8))
        return Array(digest.map { String(format: "%02X", $0) }.joined().utf8)
    }
}
