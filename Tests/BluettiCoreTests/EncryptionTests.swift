// Expected values come from NIST SP 800-38A and from bluetti-bt-lib's own
// encryption.py with the `cryptography` package
// (.agents/tasks/elite200v2-support/vectors.py and vectors.txt).
import XCTest
@testable import BluettiCore

private func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
}

private func bytes(_ hex: String) -> [UInt8] {
    var out: [UInt8] = []
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        out.append(UInt8(hex[index..<next], radix: 16)!)
        index = next
    }
    return out
}

private let challengeIV = bytes("56b80d4da723052405a25513d238e70a")
private let challengeKey = bytes("1327c87827aa44d57533b58aecdb0e37")
private let l1PublicKey = bytes("3f29e1b8b29d8422bbb0e0f09000cf2ee2931da13cdac8129f8c09deac07f519b5ac5509ca3f3f59b234b7777a231ae595ca5aa1745fd7a62bc4d02037117dd1")
private let testStationSigningKey = [UInt8](repeating: 0x33, count: 32)

final class EncryptionTests: XCTestCase {
    func testAESCBC() throws {
        let iv = bytes("000102030405060708090a0b0c0d0e0f")
        let plain = bytes("6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51")
        let cases = [
            ("2b7e151628aed2a6abf7158809cf4f3c", "7649abac8119b246cee98e9b12e9197d5086cb9b507219ee95db113a917678b2"),
            ("603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4",
             "f58c4c04d6e5f1ba779eabfb5f7bfbd69cfc4e967edb808d679f777bc6702c7d"),
        ]
        for (key, cipher) in cases {
            let encrypted = try AESCBC.encrypt(key: bytes(key), iv: iv, data: plain)
            XCTAssertEqual(hex(encrypted), cipher)
            XCTAssertEqual(try AESCBC.decrypt(key: bytes(key), iv: iv, data: encrypted), plain)
        }
        let key = bytes(cases[0].0)
        XCTAssertThrowsError(try AESCBC.encrypt(key: key, iv: iv, data: Array(plain[..<15]))) {
            XCTAssertEqual($0 as? EncryptionError, EncryptionError("encrypted data is not a multiple of 16 bytes"))
        }
        XCTAssertThrowsError(try AESCBC.decrypt(key: key, iv: iv, data: Array(plain[..<15])))
        XCTAssertThrowsError(try AESCBC.encrypt(key: Array(key[..<15]), iv: iv, data: plain))
        XCTAssertThrowsError(try AESCBC.encrypt(key: key, iv: Array(iv[..<8]), data: plain))
    }

    func testCryptoVectors() throws {
        XCTAssertEqual(hex(BluettiCrypto.md5([1, 2, 3, 4])), "08d6c05a21512a79a1dfeb9d2a8f262f")
        let a = try BluettiCrypto.keyPair(rawPrivateKey: [UInt8](repeating: 0x11, count: 32))
        let b = try BluettiCrypto.keyPair(rawPrivateKey: [UInt8](repeating: 0x22, count: 32))
        XCTAssertEqual(hex(a.publicKey), "0217e617f0b6443928278f96999e69a23a4f2c152bdf6d6cdf66e5b80282d4ed194a7debcb97712d2dda3ca85aa8765a56f45fc758599652f2897c65306e5794")
        XCTAssertEqual(hex(b.publicKey), "d65a93977caa3d1b081852ff57a79e465f1660577304baead505dd3a48589cf350185e895372df6221ea3a137557e473fddb6755f05bd507c3c533fce9c91285")
        let shared = "ccfc261f58193c98ca4ad4a53bbac6f0ee29bc4d48438090446908622ca79af6"
        XCTAssertEqual(hex(try a.sharedSecret(peerPublicKey: b.publicKey)), shared)
        XCTAssertEqual(hex(try b.sharedSecret(peerPublicKey: a.publicKey)), shared)

        XCTAssertEqual(try BluettiCrypto.signingPublicKey(rawPrivateKey: signingPrivateKeyL1), l1PublicKey)
        XCTAssertEqual(hex(stationPublicKeyK2), "a73abf5d2232c8c1c72e68304343c272495e3a8fd6f30ea96de2f4b3ce60b251ee21ac667cf8a71e18b46b664eaeffe3c489f24f695b6411db7e22ccc85a8594")
        let data = Array("signed data".utf8)
        let signature = try BluettiCrypto.sign(data, rawPrivateKey: testStationSigningKey)
        XCTAssertEqual(signature.count, 64)
        let publicKey = try BluettiCrypto.signingPublicKey(rawPrivateKey: testStationSigningKey)
        XCTAssertTrue(BluettiCrypto.verify(signature: signature, data: data, rawPublicKey: publicKey))
        var tampered = data
        tampered[0] ^= 1
        XCTAssertFalse(BluettiCrypto.verify(signature: signature, data: tampered, rawPublicKey: publicKey))
    }

    func testChallengeVector() throws {
        var session = EncryptedSession()
        let challenge = bytes("2a2a0104a1b2c3d402ef")
        XCTAssertTrue(EncryptedSession.isKeyExchange(challenge))
        XCTAssertFalse(EncryptedSession.isKeyExchange(bytes("0103020057f9ba")))
        XCTAssertEqual(try session.receive(challenge), [.send(bytes("2a2a020405a255130115"))])
        XCTAssertFalse(session.isReady)
        XCTAssertEqual(hex(hexsum([0x05, 0x80] + [UInt8](repeating: 0, count: 128))), "0085")
    }

    func testChallengeDetection() {
        let challenge = bytes("2a2a0104a1b2c3d402ef")
        XCTAssertTrue(EncryptedSession.isChallenge(challenge, afterPartialReply: false))
        // The same bytes as the continuation of a plain Modbus reply are register data.
        XCTAssertFalse(EncryptedSession.isChallenge(challenge, afterPartialReply: true))
        // Plain reply fragments that happen to start with 2a 2a.
        XCTAssertFalse(EncryptedSession.isChallenge(bytes("2a2a0104a1b2c3d40000"), afterPartialReply: false))
        XCTAssertFalse(EncryptedSession.isChallenge(bytes("2a2a2a2a00010002000300040005000600070008"), afterPartialReply: false))
        XCTAssertFalse(EncryptedSession.isChallenge(bytes("2a2a0104a1b2c3d402ef00"), afterPartialReply: false))
        // Other key-exchange messages and plain replies.
        XCTAssertFalse(EncryptedSession.isChallenge(bytes("2a2a0601000007"), afterPartialReply: false))
        XCTAssertFalse(EncryptedSession.isChallenge(bytes("0103020057f9ba"), afterPartialReply: false))
    }

    func testFrameVectors() throws {
        let accepted = bytes("2a2a0601000007")
        let encrypted = try encryptFrame(accepted, key: challengeKey, iv: challengeIV)
        XCTAssertEqual(hex(encrypted), "000778abc3159f291da7c8ba98d506ac8154")
        XCTAssertEqual(try decryptFrame(encrypted, key: challengeKey, iv: challengeIV), accepted)

        let secureKey = (0..<32).map { UInt8($0) }
        XCTAssertEqual(hex(Command.read(102, count: 1).bytes), "0103006600016415")
        let request = try encryptFrame(Command.read(102, count: 1).bytes, key: secureKey, iv: nil, seed: [1, 2, 3, 4])
        XCTAssertEqual(hex(request), "000801020304ed3ed23afd450394a46e2f03bb6bcdd5")
        let response = bytes("0007010203047dc57feb64a2f04b7390b3ae53c72153")
        XCTAssertEqual(hex(try decryptFrame(response, key: secureKey, iv: nil)), "0103020057f9ba")
        XCTAssertEqual(expectedFrameLength(response, secure: true), response.count)
        XCTAssertEqual(expectedFrameLength(encrypted, secure: false), encrypted.count)
        XCTAssertNil(expectedFrameLength([0], secure: false))
    }

    func testFullHandshakeWithSimulatedStation() throws {
        let stationSigningPublic = try BluettiCrypto.signingPublicKey(rawPrivateKey: testStationSigningKey)
        var session = EncryptedSession(stationKey: stationSigningPublic, random: { Array([1, 2, 3, 4].prefix($0)) })

        // Challenge, then the plain "challenge accepted" message, which needs no reply.
        XCTAssertEqual(try session.receive(bytes("2a2a0104a1b2c3d402ef")), [.send(bytes("2a2a020405a255130115"))])
        XCTAssertEqual(try session.receive(keyExchangeMessage(type: 3, data: [0])), [])

        // The station's signed public key, encrypted with the challenge key, in 20-byte fragments.
        let station = try BluettiCrypto.keyPair(rawPrivateKey: [UInt8](repeating: 0x44, count: 32))
        let stationSignature = try BluettiCrypto.sign(station.publicKey + challengeIV, rawPrivateKey: testStationSigningKey)
        let peerFrame = try encryptFrame(keyExchangeMessage(type: 4, data: station.publicKey + stationSignature),
                                         key: challengeKey, iv: challengeIV)
        var events: [EncryptionEvent] = []
        for start in stride(from: 0, to: peerFrame.count, by: 20) {
            let fragment = Array(peerFrame[start..<min(start + 20, peerFrame.count)])
            events = try session.receive(fragment)
            if start + 20 < peerFrame.count { XCTAssertEqual(events, []) }
        }
        guard events.count == 1, case .send(let replyFrame) = events[0] else { return XCTFail("no key reply: \(events)") }

        // Our public key, signed with L1.
        let reply = try decryptFrame(replyFrame, key: challengeKey, iv: challengeIV)
        XCTAssertEqual(reply.count, 134)
        XCTAssertEqual(hex(Array(reply[..<4])), "2a2a0580")
        XCTAssertEqual(Array(reply[132...]), hexsum(Array(reply[2..<132])))
        let ourPublicKey = Array(reply[4..<68])
        XCTAssertTrue(BluettiCrypto.verify(signature: Array(reply[68..<132]), data: ourPublicKey + challengeIV,
                                           rawPublicKey: l1PublicKey))

        // Key accepted: both sides now share the ECDH secret.
        let shared = try station.sharedSecret(peerPublicKey: ourPublicKey)
        let accepted = try encryptFrame(keyExchangeMessage(type: 6, data: [0]), key: challengeKey, iv: challengeIV)
        XCTAssertEqual(try session.receive(accepted), [.ready])
        XCTAssertTrue(session.isReady)

        // Encrypted request and response.
        let read = Command.read(102, count: 1).bytes
        let request = try session.encrypt(read)
        XCTAssertEqual(hex(Array(request[..<6])), "000801020304")
        XCTAssertEqual(try decryptFrame(request, key: shared, iv: nil), read)
        let answer = bytes("0103020057f9ba")
        let answerFrame = try encryptFrame(answer, key: shared, iv: nil, seed: [9, 8, 7, 6])
        XCTAssertEqual(try session.receive(Array(answerFrame[..<10])), [])
        XCTAssertEqual(try session.receive(Array(answerFrame[10...])), [.message(answer)])
    }

    func testHandshakeErrors() throws {
        XCTAssertThrowsError(try EncryptedSession().encrypt([1])) {
            XCTAssertEqual($0 as? EncryptionError, EncryptionError("key exchange not finished"))
        }

        // A station key signed with another key than the expected one.
        var session = EncryptedSession()
        _ = try session.receive(bytes("2a2a0104a1b2c3d402ef"))
        let station = try BluettiCrypto.keyPair(rawPrivateKey: [UInt8](repeating: 0x44, count: 32))
        let signature = try BluettiCrypto.sign(station.publicKey + challengeIV, rawPrivateKey: testStationSigningKey)
        let peerFrame = try encryptFrame(keyExchangeMessage(type: 4, data: station.publicKey + signature),
                                         key: challengeKey, iv: challengeIV)
        XCTAssertThrowsError(try session.receive(peerFrame)) {
            XCTAssertEqual($0 as? EncryptionError, EncryptionError("station key signature is invalid"))
        }

        // The station rejects our key.
        let stationSigningPublic = try BluettiCrypto.signingPublicKey(rawPrivateKey: testStationSigningKey)
        session = EncryptedSession(stationKey: stationSigningPublic)
        _ = try session.receive(bytes("2a2a0104a1b2c3d402ef"))
        _ = try session.receive(peerFrame)
        let rejected = try encryptFrame(keyExchangeMessage(type: 6, data: [1]), key: challengeKey, iv: challengeIV)
        XCTAssertThrowsError(try session.receive(rejected)) {
            XCTAssertEqual($0 as? EncryptionError, EncryptionError("station did not accept the key (code 1)"))
        }
        XCTAssertFalse(session.isReady)
    }
}
