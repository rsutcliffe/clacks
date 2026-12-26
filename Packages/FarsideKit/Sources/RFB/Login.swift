import CommonCrypto
import CryptoKit
import Foundation

public struct Credentials: Sendable {
    public var username: String
    public var password: String
    public init(username: String, password: String) {
        self.username = username
        self.password = password
    }
}

/// The two sign-ins macOS Screen Sharing accepts from other viewers.
package enum Login {
    package static let none: UInt8 = 1, vncPassword: UInt8 = 2, mac: UInt8 = 30

    package static func choose(from offered: [UInt8], hasUsername: Bool) throws -> UInt8 {
        if offered.contains(none) { return none }
        if offered.contains(mac), hasUsername { return mac }
        if offered.contains(vncPassword) { return vncPassword }
        if offered.contains(mac) { throw RFBError.needsUsername }
        throw RFBError.unsupportedLogin(offered)
    }

    /// Security type 30: Diffie-Hellman, then the name and password under AES-128 keyed by an MD5 of the secret.
    /// The sizes and the MD5 are the Mac's choice. This protects the password only, never the session.
    package static func macResponse(generator: UInt16, prime: [UInt8], serverPublic: [UInt8], credentials: Credentials,
                            privateKey: [UInt8]? = nil, padding: [UInt8]? = nil) throws -> Data {
        let size = prime.count
        guard serverPublic.count == size, generator >= 2 else { throw RFBError.badData("key agreement") }
        // 0, 1 and p-1 would make the secret guessable.
        var limit = prime
        limit[size - 1] &= 0xFE
        let one = [UInt8](repeating: 0, count: size - 1) + [1]
        guard ModPow.isLess(one, serverPublic), ModPow.isLess(serverPublic, limit) else { throw RFBError.badData("key agreement") }

        // 512 bits is ample; a secret as long as a 4096-bit prime takes a Debug build on an iPad past the sign-in deadline.
        let secretExponent = privateKey ?? random(min(size, 64))
        guard let ours = ModPow.compute(base: [UInt8(generator >> 8), UInt8(generator & 0xFF)], exponent: secretExponent, modulus: prime),
              let shared = ModPow.compute(base: serverPublic, exponent: secretExponent, modulus: prime)
        else { throw RFBError.badData("key agreement") }

        var plain = padding ?? random(128)
        try place(credentials.username, in: &plain, at: 0)
        try place(credentials.password, in: &plain, at: 64)
        let key = Array(Insecure.MD5.hash(data: shared))
        return Data(try crypt(plain, key: key, algorithm: CCAlgorithm(kCCAlgorithmAES)) + ours)
    }

    /// Security type 2: the 16-byte challenge under DES, keyed by the first eight characters with their bits reversed.
    package static func vncResponse(challenge: [UInt8], password: String) throws -> Data {
        var key = Array(password.utf8.prefix(8)).map { byte in (0..<8).reduce(UInt8(0)) { $0 | (byte >> $1 & 1) << (7 - $1) } }
        key += [UInt8](repeating: 0, count: 8 - key.count)
        return Data(try crypt(challenge, key: key, algorithm: CCAlgorithm(kCCAlgorithmDES)))
    }

    private static func place(_ text: String, in plain: inout [UInt8], at offset: Int) throws {
        let bytes = Array(text.utf8)
        guard bytes.count <= 63, !bytes.contains(0) else { throw RFBError.credentialTooLong }
        plain.replaceSubrange(offset..<(offset + bytes.count + 1), with: bytes + [0])
    }

    package static func random(_ count: Int) -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return (0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) }
    }

    package static func crypt(_ input: [UInt8], key: [UInt8], algorithm: CCAlgorithm, decrypt: Bool = false) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: input.count)
        var moved = 0
        let status = CCCrypt(CCOperation(decrypt ? kCCDecrypt : kCCEncrypt), algorithm, CCOptions(kCCOptionECBMode),
                             key, key.count, nil, input, input.count, &out, out.count, &moved)
        guard status == kCCSuccess, moved == input.count else { throw RFBError.badData("encryption") }
        return out
    }
}
