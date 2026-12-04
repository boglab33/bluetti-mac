// BLE encryption used by newer Bluetti stations (for example the Elite 200 V2).
//
// Protocol: the station sends a plain challenge ("**" key-exchange message).
// We derive a temporary AES-128 key and IV from it, then both sides swap
// signed P-256 public keys inside that temporary channel and switch to an
// AES-256 key from ECDH. After that every Modbus frame travels as
// [BE16 length, 4-byte IV seed, AES-CBC(zero-padded frame)], IV = MD5(seed).
// The static AES key and the two signing keys were extracted from BLUETTI
// firmware/apps by the projects below; BLUETTI may change them in new firmware.
//
// Ported from bluetti-bt-lib (https://github.com/Patrick762/bluetti-bt-lib),
// bluetti_bt_lib/bluetooth/encryption.py and the notification handler in
// device_reader.py:
//
// MIT License
//
// Copyright (c) 2025 Patrick762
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
//
// which is based on bluetti_mqtt (https://github.com/nhurman/bluetti_mqtt,
// bluetti_mqtt/bluetooth/encryption.py @ b746f17):
//
// MIT License
//
// Copyright 2022 Stephen Augenstein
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

private func bytes(hex: String) -> [UInt8] {
    var out: [UInt8] = []
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        out.append(UInt8(hex[index..<next], radix: 16)!)
        index = next
    }
    return out
}

/// XORed with the challenge IV to get the temporary AES key.
let localAESKey = bytes(hex: "459FC535808941F17091E0993EE3E93D")
/// Signs our public key during the key exchange.
let signingPrivateKeyL1 = bytes(hex: "4F19A16E3E87BDD9BD24D3E5495B88041511943CBC8B969ADE9641D0F56AF337")
/// Verifies the station's public key (raw X‖Y; the DER prefix of the upstream constant is stripped).
public let stationPublicKeyK2 = bytes(hex:
    "A73ABF5D2232C8C1C72E68304343C272495E3A8FD6F30EA96DE2F4B3CE60B251" +
    "EE21AC667CF8A71E18B46B664EAEFFE3C489F24F695B6411DB7E22CCC85A8594")

private let kexMagic: [UInt8] = [0x2a, 0x2a]

/// Byte sum as 2 bytes, big endian.
func hexsum(_ body: [UInt8]) -> [UInt8] {
    let sum = body.reduce(UInt16(0)) { $0 &+ UInt16($1) }
    return [UInt8(sum >> 8), UInt8(sum & 0xff)]
}

/// Key-exchange message: "**" | type, length, data | checksum.
func keyExchangeMessage(type: UInt8, data: [UInt8]) -> [UInt8] {
    let body = [type, UInt8(data.count)] + data
    return kexMagic + body + hexsum(body)
}

/// Encrypts one frame. With an IV (handshake) the header is the 2-byte length;
/// without one the IV is MD5(seed) and the 4-byte seed follows the length.
func encryptFrame(_ plain: [UInt8], key: [UInt8], iv: [UInt8]?, seed: [UInt8] = []) throws -> [UInt8] {
    var header = [UInt8((plain.count >> 8) & 0xff), UInt8(plain.count & 0xff)]
    let frameIV: [UInt8]
    if let iv {
        frameIV = iv
    } else {
        frameIV = BluettiCrypto.md5(seed)
        header += seed
    }
    let padded = plain + [UInt8](repeating: 0, count: (16 - plain.count % 16) % 16)
    return header + (try AESCBC.encrypt(key: key, iv: frameIV, data: padded))
}

func decryptFrame(_ frame: [UInt8], key: [UInt8], iv: [UInt8]?) throws -> [UInt8] {
    guard frame.count >= (iv == nil ? 6 : 2) else { throw EncryptionError("encrypted frame is too short") }
    let length = Int(frame[0]) << 8 | Int(frame[1])
    let frameIV: [UInt8]
    let cipher: [UInt8]
    if let iv {
        frameIV = iv
        cipher = Array(frame[2...])
    } else {
        frameIV = BluettiCrypto.md5(Array(frame[2..<6]))
        cipher = Array(frame[6...])
    }
    return Array(try AESCBC.decrypt(key: key, iv: frameIV, data: cipher).prefix(length))
}

/// Total length of the encrypted frame starting `buffer`, or nil if the header is incomplete.
func expectedFrameLength(_ buffer: [UInt8], secure: Bool) -> Int? {
    guard buffer.count >= 2 else { return nil }
    let length = Int(buffer[0]) << 8 | Int(buffer[1])
    return (secure ? 6 : 2) + (length + 15) / 16 * 16
}

public enum EncryptionEvent: Equatable {
    /// Bytes to write to the station.
    case send([UInt8])
    /// The key exchange finished; `encrypt` can be used.
    case ready
    /// A decrypted message from the station (a Modbus frame).
    case message([UInt8])
}

/// The client side of one encrypted BLE connection. Feed every notification to
/// `receive`, write out `.send` events, and use `encrypt` for requests once ready.
public struct EncryptedSession {
    public private(set) var isReady = false
    private let stationKey: [UInt8]
    private let random: @Sendable (Int) -> [UInt8]
    private var challengeKey: [UInt8]?
    private var challengeIV: [UInt8] = []
    private var peerKey: [UInt8] = []
    private var keyPair: BluettiCrypto.KeyPair?
    private var secureKey: [UInt8] = []
    private var buffer: [UInt8] = []

    public init(stationKey: [UInt8] = stationPublicKeyK2,
                random: @escaping @Sendable (Int) -> [UInt8] = { EncryptedSession.systemRandom($0) }) {
        self.stationKey = stationKey
        self.random = random
    }

    public static func systemRandom(_ count: Int) -> [UInt8] {
        (0..<count).map { _ in UInt8.random(in: .min ... .max) }
    }

    public static func isKeyExchange(_ data: [UInt8]) -> Bool {
        data.count >= 6 && data[0] == 0x2a && data[1] == 0x2a
    }

    /// True if `data` is the station's plain challenge that starts the key exchange
    /// (`2a 2a 01 04`, 4 bytes, valid byte sum). Used to detect encryption on a link
    /// without a session. `afterPartialReply`: a plain Modbus reply is half assembled,
    /// so `data` is its continuation, whose register data can start with `2a 2a`.
    public static func isChallenge(_ data: [UInt8], afterPartialReply: Bool) -> Bool {
        guard !afterPartialReply, data.count == 10, data[0] == 0x2a, data[1] == 0x2a,
              data[2] == 1, data[3] == 4 else { return false }
        return hexsum(Array(data[2..<8])) == Array(data[8...])
    }

    public func encrypt(_ plain: [UInt8]) throws -> [UInt8] {
        guard isReady else { throw EncryptionError("key exchange not finished") }
        return try encryptFrame(plain, key: secureKey, iv: nil, seed: random(4))
    }

    public mutating func receive(_ data: [UInt8]) throws -> [EncryptionEvent] {
        if buffer.isEmpty && Self.isKeyExchange(data) {
            return try plainKeyExchange(data)
        }
        guard let challengeKey else { return [] }
        buffer += data
        var events: [EncryptionEvent] = []
        while let length = expectedFrameLength(buffer, secure: isReady), buffer.count >= length {
            let frame = Array(buffer[..<length])
            buffer.removeFirst(length)
            let plain = try isReady
                ? decryptFrame(frame, key: secureKey, iv: nil)
                : decryptFrame(frame, key: challengeKey, iv: challengeIV)
            if Self.isKeyExchange(plain) {
                events += try channelKeyExchange(plain, challengeKey: challengeKey)
            } else {
                events.append(.message(plain))
            }
        }
        return events
    }

    private static func split(_ message: [UInt8]) -> (type: UInt8, data: [UInt8]) {
        let body = Array(message[2..<(message.count - 2)])
        return (body[0], Array(body[2...]))
    }

    private mutating func plainKeyExchange(_ message: [UInt8]) throws -> [EncryptionEvent] {
        let (type, data) = Self.split(message)
        guard type == 1 else { return [] }
        if isReady { throw EncryptionError("station restarted the key exchange") }
        guard data.count == 4 else { throw EncryptionError("unexpected challenge length \(data.count)") }
        let iv = BluettiCrypto.md5(data.reversed())
        challengeIV = iv
        challengeKey = zip(iv, localAESKey).map { $0 ^ $1 }
        return [.send(keyExchangeMessage(type: 2, data: Array(iv[8..<12])))]
    }

    private mutating func channelKeyExchange(_ message: [UInt8], challengeKey: [UInt8]) throws -> [EncryptionEvent] {
        let (type, data) = Self.split(message)
        switch type {
        case 4:
            guard data.count == 128 else { throw EncryptionError("unexpected station key length \(data.count)") }
            let key = Array(data[..<64])
            guard BluettiCrypto.verify(signature: Array(data[64...]), data: key + challengeIV, rawPublicKey: stationKey)
            else { throw EncryptionError("station key signature is invalid") }
            peerKey = key
            let pair = BluettiCrypto.newKeyPair()
            keyPair = pair
            let signature = try BluettiCrypto.sign(pair.publicKey + challengeIV, rawPrivateKey: signingPrivateKeyL1)
            let reply = keyExchangeMessage(type: 5, data: pair.publicKey + signature)
            return [.send(try encryptFrame(reply, key: challengeKey, iv: challengeIV))]
        case 6:
            guard data == [0] else {
                throw EncryptionError("station did not accept the key (code \(data.first.map(String.init) ?? "none"))")
            }
            guard let keyPair else { throw EncryptionError("station accepted a key that was never sent") }
            do {
                secureKey = try keyPair.sharedSecret(peerPublicKey: peerKey)
            } catch {
                throw EncryptionError("station sent an invalid public key")
            }
            isReady = true
            return [.ready]
        default:
            throw EncryptionError("station restarted the key exchange")
        }
    }
}
