// Expected values were computed independently: scalar multiples of G with a
// textbook affine implementation in pure Python (big integers, pow(x, -1, p)),
// and the ECDH vector with OpenSSL (`openssl genpkey -pkeyopt
// ec_paramgen_curve:secp160r1`, `openssl pkeyutl -derive`), cross-checked
// against the same Python script.
import XCTest
@testable import BluettiCore

private func hexString(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
}

private func hexBytes(_ hex: String) -> [UInt8] {
    Secp160r1.bytes(fromHex: hex)
}

/// scalar × G as X||Y hex, or nil for the point at infinity.
private func multiplyG(_ scalarHex: String) -> String? {
    Secp160r1.multiply(hexBytes(scalarHex), Secp160r1.generator).map { hexString($0.x.bytes + $0.y.bytes) }
}

final class Secp160r1Tests: XCTestCase {
    private let n = "0100000000000000000001f4c8f927aed3ca752257"
    private let gx = "4a96b5688ef573284664698968c38bb913cbfc82"
    private let gy = "23a628553168947d59dcc912042351377ac5fb32"

    func testGeneratorIsOnCurve() {
        XCTAssertTrue(Secp160r1.isOnCurve(Secp160r1.generator))
    }

    func testOrderTimesGeneratorIsInfinity() {
        XCTAssertNil(multiplyG(n))
        XCTAssertNil(multiplyG("00"))
    }

    func testOrderMinusOneTimesGeneratorIsMinusG() {
        // −G = (Gx, p − Gy)
        XCTAssertEqual(
            multiplyG("0100000000000000000001f4c8f927aed3ca752256"),
            gx + "dc59d7aace976b82a62336edfbdcaec8053a04cd")
        XCTAssertEqual(
            (Secp160r1.Field.zero - Secp160r1.generator.y).bytes,
            hexBytes("dc59d7aace976b82a62336edfbdcaec8053a04cd"))
    }

    func testKnownMultiplesOfGenerator() {
        let vectors: [(String, String)] = [
            ("01", gx + gy),
            ("02", "02f997f33c5ed04c55d3edf8675d3e92e8f46686f083a323482993e9440e817e21cfb7737df8797b"),
            ("03", "7b76ff541ef363f2df13de1650bd48daa958bc59c915ca790d8c8877b55be0079d12854ffe9f6f5a"),
            ("07", "7a7f99d56472f619577c4e8c9b3a35e9614721888955c17a4aa7b3ca673c6d55ee00fae62552e356"),
            ("deadbeef", "e0339b3160311f83273cc1c108d126347876909e719561e79be28cde632a795d02c33f2935924d2a"),
            ("00fedcba9876543210fedcba9876543210fedcba98",
             "59387ed7cb06a8b888459585789e7b8d4435d744b339b93ca73f1889f6e206ec067c45f1a30e867e"),
        ]
        for (scalar, expected) in vectors {
            XCTAssertEqual(multiplyG(scalar), expected, "scalar \(scalar)")
        }
    }

    func testOpenSSLVector() throws {
        let privateA = hexBytes("00a2cc597b76a880339f0c3783e29d9a5d2391c1db")
        let privateB = hexBytes("0002f140ea9daae8b84ec2eef4d3e63f6415056ba0")
        let publicA = hexBytes(
            "59c70962d9b185e5773809c233b42ce9e8a00b5c6cb47ab05acaa97bcab7e89726217b4cd3363e2d")
        let publicB = hexBytes(
            "f4f7e2623faabdb9025a7bb03cdff54239ef7407f403d3d15de5f2602b1d4d4887e01d3e594590e7")
        let expected = "905aa6fa8a5e257bd2243edc3911871beb6544cd"

        XCTAssertEqual(hexString(try Secp160r1.sharedSecret(privateKey: privateA, peerPublicKey: publicB)), expected)
        XCTAssertEqual(hexString(try Secp160r1.sharedSecret(privateKey: privateB, peerPublicKey: publicA)), expected)
        // 20-byte private keys (leading zero dropped) are accepted too.
        XCTAssertEqual(
            hexString(try Secp160r1.sharedSecret(privateKey: Array(privateB.dropFirst()), peerPublicKey: publicA)),
            expected)
        // The public keys are the private scalars times G.
        XCTAssertEqual(multiplyG(hexString(privateA)), hexString(publicA))
        XCTAssertEqual(multiplyG(hexString(privateB)), hexString(publicB))
    }

    func testKeyPairShapeAndSharedSecretSymmetry() throws {
        for _ in 0..<5 {
            let alice = Secp160r1.newKeyPair()
            let bob = Secp160r1.newKeyPair()
            XCTAssertEqual(alice.privateKey.count, 21)
            XCTAssertEqual(alice.publicKey.count, 40)
            XCTAssertLessThanOrEqual(alice.privateKey[0], 1)
            XCTAssertTrue(Secp160r1.isValidScalar(alice.privateKey))
            XCTAssertNotEqual(alice.privateKey, bob.privateKey)
            XCTAssertEqual(multiplyG(hexString(alice.privateKey)), hexString(alice.publicKey))

            let secretA = try Secp160r1.sharedSecret(privateKey: alice.privateKey, peerPublicKey: bob.publicKey)
            let secretB = try Secp160r1.sharedSecret(privateKey: bob.privateKey, peerPublicKey: alice.publicKey)
            XCTAssertEqual(secretA.count, 20)
            XCTAssertEqual(secretA, secretB)
        }
    }

    func testRejectsBadPublicKeys() {
        let privateKey = Secp160r1.newKeyPair().privateKey
        let valid = hexBytes(gx + gy)
        XCTAssertNoThrow(try Secp160r1.sharedSecret(privateKey: privateKey, peerPublicKey: valid))

        var offCurve = valid
        offCurve[39] ^= 0x01
        let tooShort = Array(valid.dropLast())
        let withPrefix = [0x04] + valid
        let zero = [UInt8](repeating: 0, count: 40)
        // x = p is not a valid coordinate even though p ≡ 0.
        let xIsP = hexBytes("ffffffffffffffffffffffffffffffff7fffffff") + Array(valid[20...])
        for bad in [offCurve, tooShort, withPrefix, zero, xIsP, []] {
            XCTAssertThrowsError(try Secp160r1.sharedSecret(privateKey: privateKey, peerPublicKey: bad)) {
                XCTAssertTrue($0 is EncryptionError)
            }
        }
    }

    func testRejectsBadPrivateKeys() {
        let peer = hexBytes(gx + gy)
        for bad in [[UInt8](repeating: 0, count: 21), hexBytes(n), [0x02] + [UInt8](repeating: 0, count: 20),
                    [UInt8](repeating: 1, count: 19), [UInt8](repeating: 1, count: 22)] {
            XCTAssertThrowsError(try Secp160r1.sharedSecret(privateKey: bad, peerPublicKey: peer)) {
                XCTAssertTrue($0 is EncryptionError)
            }
        }
    }

    func testFieldArithmetic() {
        typealias F = Secp160r1.Field
        let x = F(hex: gx), y = F(hex: gy)
        XCTAssertEqual(x * x.inverse(), .one)
        XCTAssertEqual((x - y) + y, x)
        XCTAssertEqual(F(hex: "ffffffffffffffffffffffffffffffff7ffffffe") + .one, .zero) // (p − 1) + 1
        XCTAssertEqual(F.zero - .one, F(hex: "ffffffffffffffffffffffffffffffff7ffffffe"))
        // (p − 1)² = 1
        let minusOne = F(hex: "ffffffffffffffffffffffffffffffff7ffffffe")
        XCTAssertEqual(minusOne * minusOne, .one)
    }
}
