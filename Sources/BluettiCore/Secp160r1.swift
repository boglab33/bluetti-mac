// Elliptic-curve Diffie-Hellman on secp160r1, the curve EcoFlow's BLE
// handshake uses. CryptoKit and swift-crypto do not offer this curve, so this
// file implements it in plain Swift: 160-bit field arithmetic modulo p,
// Jacobian point doubling/addition and double-and-add scalar multiplication.
//
// Curve parameters: SEC 2 v1.0 ("Recommended Elliptic Curve Domain
// Parameters", Certicom 2000), section 2.4.2, secp160r1. They match OpenSSL's
// `openssl ecparam -name secp160r1` and the EcoFlow reference clients.
//
// NOT constant-time: scalar multiplication branches on key bits and the
// big-integer code takes data-dependent paths. That is acceptable here: the
// keys are ephemeral (a fresh pair per BLE connection), the attacker would need
// precise timing of this process from within Bluetooth range, and secp160r1
// itself offers only ~80-bit security, so the handshake is obfuscation for a
// local link rather than strong cryptography. Do not reuse this for anything
// that needs side-channel resistance.

public enum Secp160r1 {
    /// A new key pair: private scalar (21 bytes big-endian) and public key X||Y (20 + 20 bytes big-endian).
    public static func newKeyPair() -> (privateKey: [UInt8], publicKey: [UInt8]) {
        var rng = SystemRandomNumberGenerator()
        while true {
            // Rejection sampling: 161 random bits, keep values in [1, n - 1].
            var scalar = (0..<scalarLength).map { _ in UInt8.random(in: .min ... .max, using: &rng) }
            scalar[0] &= 0x01
            guard isValidScalar(scalar), let point = multiply(scalar, generator) else { continue }
            return (scalar, point.x.bytes + point.y.bytes)
        }
    }

    /// ECDH: the X coordinate (20 bytes big-endian) of privateKey × peer point.
    public static func sharedSecret(privateKey: [UInt8], peerPublicKey: [UInt8]) throws -> [UInt8] {
        guard privateKey.count == 20 || privateKey.count == scalarLength else {
            throw EncryptionError("secp160r1 private key must be 20 or 21 bytes")
        }
        let scalar = [UInt8](repeating: 0, count: scalarLength - privateKey.count) + privateKey
        guard isValidScalar(scalar) else { throw EncryptionError("secp160r1 private key is out of range") }
        let peer = try decodePoint(peerPublicKey)
        guard let shared = multiply(scalar, peer) else {
            throw EncryptionError("secp160r1 shared secret is the point at infinity")
        }
        return shared.x.bytes
    }

    // MARK: - Curve parameters (SEC 2, secp160r1)

    /// The order n is 161 bits, so scalars take 21 bytes.
    static let scalarLength = 21
    // p = 2^160 − 2^31 − 1 = ffffffff ffffffff ffffffff ffffffff 7fffffff; see Field.
    /// a = p − 3; the doubling formula below relies on a = −3.
    static let a = Field(hex: "ffffffffffffffffffffffffffffffff7ffffffc")
    static let b = Field(hex: "1c97befc54bd7a8b65acf89f81d4d4adc565fa45")
    static let generator = AffinePoint(
        x: Field(hex: "4a96b5688ef573284664698968c38bb913cbfc82"),
        y: Field(hex: "23a628553168947d59dcc912042351377ac5fb32"))
    /// n, big-endian, 21 bytes.
    static let order: [UInt8] = bytes(fromHex: "0100000000000000000001f4c8f927aed3ca752257")

    // MARK: - Points

    struct AffinePoint: Equatable {
        var x: Field
        var y: Field
    }

    /// Jacobian coordinates: (X, Y, Z) is the affine point (X / Z², Y / Z³); Z = 0 is infinity.
    struct JacobianPoint {
        var x: Field
        var y: Field
        var z: Field

        static let infinity = JacobianPoint(x: .one, y: .one, z: .zero)
        var isInfinity: Bool { z.isZero }

        init(x: Field, y: Field, z: Field) {
            self.x = x
            self.y = y
            self.z = z
        }

        init(_ point: AffinePoint) {
            self.init(x: point.x, y: point.y, z: .one)
        }

        var affine: AffinePoint? {
            guard !isInfinity else { return nil }
            let zInverse = z.inverse()
            let zInverse2 = zInverse * zInverse
            return AffinePoint(x: x * zInverse2, y: y * zInverse2 * zInverse)
        }

        /// 2P, using the a = −3 formula ("dbl-2001-b" in the Explicit-Formulas Database).
        func doubled() -> JacobianPoint {
            guard !isInfinity, !y.isZero else { return .infinity }
            let delta = z * z
            let gamma = y * y
            let beta = x * gamma
            let t = (x - delta) * (x + delta)
            let alpha = t + t + t
            let beta4 = beta + beta + beta + beta
            let x3 = alpha * alpha - (beta4 + beta4)
            let yz = y + z
            let z3 = yz * yz - gamma - delta
            let gamma2 = gamma * gamma
            let gamma2x8 = gamma2 + gamma2 + gamma2 + gamma2 + gamma2 + gamma2 + gamma2 + gamma2
            let y3 = alpha * (beta4 - x3) - gamma2x8
            return JacobianPoint(x: x3, y: y3, z: z3)
        }

        /// P + Q (general Jacobian addition; falls back to doubling when P = Q).
        static func + (lhs: JacobianPoint, rhs: JacobianPoint) -> JacobianPoint {
            if lhs.isInfinity { return rhs }
            if rhs.isInfinity { return lhs }
            let z1z1 = lhs.z * lhs.z
            let z2z2 = rhs.z * rhs.z
            let u1 = lhs.x * z2z2
            let u2 = rhs.x * z1z1
            let s1 = lhs.y * z2z2 * rhs.z
            let s2 = rhs.y * z1z1 * lhs.z
            if u1 == u2 {
                return s1 == s2 ? lhs.doubled() : .infinity
            }
            let h = u2 - u1
            let r = s2 - s1
            let hh = h * h
            let hhh = hh * h
            let v = u1 * hh
            let x3 = r * r - hhh - (v + v)
            let y3 = r * (v - x3) - s1 * hhh
            let z3 = h * lhs.z * rhs.z
            return JacobianPoint(x: x3, y: y3, z: z3)
        }
    }

    /// scalar × point by left-to-right double-and-add; nil for the point at infinity.
    static func multiply(_ scalar: [UInt8], _ point: AffinePoint) -> AffinePoint? {
        let base = JacobianPoint(point)
        var result = JacobianPoint.infinity
        for byte in scalar {
            for bit in stride(from: 7, through: 0, by: -1) {
                result = result.doubled()
                if (byte >> UInt8(bit)) & 1 == 1 { result = result + base }
            }
        }
        return result.affine
    }

    static func isOnCurve(_ point: AffinePoint) -> Bool {
        let x = point.x
        return point.y * point.y == x * x * x + a * x + b
    }

    /// Parses X||Y (20 + 20 bytes) and checks the point lies on the curve.
    static func decodePoint(_ bytes: [UInt8]) throws -> AffinePoint {
        guard bytes.count == 40 else { throw EncryptionError("secp160r1 public key must be 40 bytes (X||Y)") }
        guard let x = Field(canonical: Array(bytes[0..<20])), let y = Field(canonical: Array(bytes[20..<40])) else {
            throw EncryptionError("secp160r1 public key coordinate is not below p")
        }
        let point = AffinePoint(x: x, y: y)
        guard isOnCurve(point) else { throw EncryptionError("secp160r1 public key is not on the curve") }
        return point
    }

    /// 1 ≤ scalar < n, for a 21-byte big-endian scalar.
    static func isValidScalar(_ scalar: [UInt8]) -> Bool {
        scalar.contains { $0 != 0 } && scalar.lexicographicallyPrecedes(order)
    }

    static func bytes(fromHex hex: String) -> [UInt8] {
        let digits = Array(hex.utf8)
        return stride(from: 0, to: digits.count, by: 2).map {
            UInt8(String(decoding: digits[$0..<$0 + 2], as: UTF8.self), radix: 16)!
        }
    }
}

// MARK: - Field arithmetic modulo p

extension Secp160r1 {
    /// An element of GF(p), always fully reduced (0 ≤ value < p).
    /// Stored as five 32-bit limbs, least significant first.
    struct Field: Equatable {
        private(set) var limbs: [UInt32]

        static let zero = Field(limbs: [0, 0, 0, 0, 0])
        static let one = Field(limbs: [1, 0, 0, 0, 0])

        private init(limbs: [UInt32]) {
            self.limbs = limbs
        }

        init(hex: String) {
            self.init(canonical: Secp160r1.bytes(fromHex: hex))!
        }

        /// 20 big-endian bytes; nil when the value is not below p.
        init?(canonical bytes: [UInt8]) {
            precondition(bytes.count == 20)
            var limbs = [UInt32](repeating: 0, count: 5)
            for (index, byte) in bytes.reversed().enumerated() {
                limbs[index / 4] |= UInt32(byte) << UInt32(8 * (index % 4))
            }
            guard Field.isBelowP(limbs) else { return nil }
            self.limbs = limbs
        }

        /// 20 big-endian bytes.
        var bytes: [UInt8] {
            (0..<20).reversed().map { UInt8(truncatingIfNeeded: limbs[$0 / 4] >> UInt32(8 * ($0 % 4))) }
        }

        var isZero: Bool { limbs.allSatisfy { $0 == 0 } }

        static func + (lhs: Field, rhs: Field) -> Field {
            var sum = [UInt32](repeating: 0, count: 6)
            var carry: UInt64 = 0
            for i in 0..<5 {
                let value = UInt64(lhs.limbs[i]) + UInt64(rhs.limbs[i]) + carry
                sum[i] = UInt32(truncatingIfNeeded: value)
                carry = value >> 32
            }
            sum[5] = UInt32(carry)
            return reduce(sum)
        }

        static func - (lhs: Field, rhs: Field) -> Field {
            var difference = [UInt32](repeating: 0, count: 5)
            var borrow: Int64 = 0
            for i in 0..<5 {
                var value = Int64(lhs.limbs[i]) - Int64(rhs.limbs[i]) - borrow
                borrow = value < 0 ? 1 : 0
                if value < 0 { value += 1 << 32 }
                difference[i] = UInt32(value)
            }
            guard borrow == 1 else { return Field(limbs: difference) }
            // lhs < rhs: the wrapped result is lhs − rhs + 2^160; add p − 2^160 = −(2^31 + 1).
            var carry: Int64 = 0
            let correction: [Int64] = [-(1 << 31) - 1, 0, 0, 0, 0]
            for i in 0..<5 {
                var value = Int64(difference[i]) + correction[i] + carry
                carry = value < 0 ? -1 : 0
                if value < 0 { value += 1 << 32 }
                difference[i] = UInt32(value)
            }
            return Field(limbs: difference)
        }

        static func * (lhs: Field, rhs: Field) -> Field {
            // Schoolbook 5 × 5 limbs into a 10-limb product.
            var product = [UInt32](repeating: 0, count: 10)
            for i in 0..<5 {
                var carry: UInt64 = 0
                for j in 0..<5 {
                    let value = UInt64(lhs.limbs[i]) * UInt64(rhs.limbs[j]) + UInt64(product[i + j]) + carry
                    product[i + j] = UInt32(truncatingIfNeeded: value)
                    carry = value >> 32
                }
                product[i + 5] = UInt32(carry)
            }
            return reduce(product)
        }

        /// a^(p − 2) = a^(−1) by Fermat's little theorem. The inverse of 0 is 0.
        func inverse() -> Field {
            var exponent = Field.pLimbs
            exponent[0] -= 2
            var result = Field.one
            for limb in exponent.reversed() {
                for bit in stride(from: 31, through: 0, by: -1) {
                    result = result * result
                    if (limb >> UInt32(bit)) & 1 == 1 { result = result * self }
                }
            }
            return result
        }

        /// Reduces any number of limbs modulo p using 2^160 ≡ 2^31 + 1 (mod p):
        /// a value hi·2^160 + lo is folded into lo + hi·(2^31 + 1) until it fits
        /// in 160 bits, then p is subtracted while the value is still ≥ p.
        private static func reduce(_ input: [UInt32]) -> Field {
            let fold: UInt64 = (1 << 31) + 1
            var value = input
            while value.count > 5 && value[5...].contains(where: { $0 != 0 }) {
                let low = value[0..<5]
                let high = Array(value[5...])
                var folded: [UInt32] = []
                var carry: UInt64 = 0
                for i in 0..<max(5, high.count) {
                    let l = i < 5 ? UInt64(low[i]) : 0
                    let h = i < high.count ? UInt64(high[i]) : 0
                    let sum = h * fold + l + carry
                    folded.append(UInt32(truncatingIfNeeded: sum))
                    carry = sum >> 32
                }
                folded.append(UInt32(carry))
                value = folded
            }
            var result = Field(limbs: Array(value.prefix(5)) + [UInt32](repeating: 0, count: max(0, 5 - value.count)))
            while !isBelowP(result.limbs) {
                result = subtractP(result.limbs)
            }
            return result
        }

        /// p = 2^160 − 2^31 − 1, least significant limb first.
        static let pLimbs: [UInt32] = [0x7fff_ffff, 0xffff_ffff, 0xffff_ffff, 0xffff_ffff, 0xffff_ffff]

        private static func isBelowP(_ limbs: [UInt32]) -> Bool {
            for i in stride(from: 4, through: 0, by: -1) where limbs[i] != pLimbs[i] {
                return limbs[i] < pLimbs[i]
            }
            return false
        }

        /// limbs − p for a 160-bit value known to be ≥ p.
        private static func subtractP(_ limbs: [UInt32]) -> Field {
            var difference = [UInt32](repeating: 0, count: 5)
            var borrow: UInt32 = 0
            for i in 0..<5 {
                let (partial, overflow1) = limbs[i].subtractingReportingOverflow(pLimbs[i])
                let (value, overflow2) = partial.subtractingReportingOverflow(borrow)
                difference[i] = value
                borrow = (overflow1 || overflow2) ? 1 : 0
            }
            return Field(limbs: difference)
        }
    }
}
