// MD5, ECDH P-256 and ECDSA P-256/SHA-256 for the BLE encryption handshake.
//
// This is the only BluettiCore file that imports a crypto library: the system
// CryptoKit on macOS, and apple/swift-crypto (same API) on Linux, so the core
// still builds and tests there. Public keys and signatures use the 64-byte raw
// form (X‖Y and r‖s) that Bluetti stations send.
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

enum BluettiCrypto {
    static func md5(_ data: [UInt8]) -> [UInt8] {
        Array(Insecure.MD5.hash(data: data))
    }

    struct KeyPair {
        private let privateKey: P256.KeyAgreement.PrivateKey
        /// 64 bytes, X‖Y.
        let publicKey: [UInt8]

        init(_ privateKey: P256.KeyAgreement.PrivateKey) {
            self.privateKey = privateKey
            publicKey = Array(privateKey.publicKey.rawRepresentation)
        }

        /// The 32-byte ECDH shared secret (the X coordinate).
        func sharedSecret(peerPublicKey: [UInt8]) throws -> [UInt8] {
            let peer = try P256.KeyAgreement.PublicKey(rawRepresentation: peerPublicKey)
            let secret = try privateKey.sharedSecretFromKeyAgreement(with: peer)
            return secret.withUnsafeBytes { Array($0) }
        }
    }

    static func newKeyPair() -> KeyPair {
        KeyPair(P256.KeyAgreement.PrivateKey())
    }

    static func keyPair(rawPrivateKey: [UInt8]) throws -> KeyPair {
        KeyPair(try P256.KeyAgreement.PrivateKey(rawRepresentation: rawPrivateKey))
    }

    /// ECDSA over SHA-256(data); returns the 64-byte r‖s signature.
    static func sign(_ data: [UInt8], rawPrivateKey: [UInt8]) throws -> [UInt8] {
        let key = try P256.Signing.PrivateKey(rawRepresentation: rawPrivateKey)
        return Array(try key.signature(for: data).rawRepresentation)
    }

    static func verify(signature: [UInt8], data: [UInt8], rawPublicKey: [UInt8]) -> Bool {
        guard let key = try? P256.Signing.PublicKey(rawRepresentation: rawPublicKey),
              let sig = try? P256.Signing.ECDSASignature(rawRepresentation: signature)
        else { return false }
        return key.isValidSignature(sig, for: data)
    }

    static func signingPublicKey(rawPrivateKey: [UInt8]) throws -> [UInt8] {
        Array(try P256.Signing.PrivateKey(rawRepresentation: rawPrivateKey).publicKey.rawRepresentation)
    }
}
