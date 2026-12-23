import CryptoKit
import Foundation
import Network
import Security

/// The second way in: QUIC, where one lost packet of picture does not hold up the pointer or the sound.
/// QUIC cannot use a shared key, so the helper has a certificate. The iPad learns its fingerprint over the
/// first, keyed, connection, and then shows the helper that it holds the key.
enum Quic {
    static let protocolName = "farside-1"
    /// What a stream after the first is for.
    static let video: UInt8 = 1, sound: UInt8 = 2

    /// The iPad's proof that it is paired: its key's name, a fresh number, and both bound to this certificate with the secret.
    static func proof(_ key: PairedKey, fingerprint: Data) -> Data {
        let number = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        return key.id + number + mac(key, fingerprint, number)
    }

    static func isPaired(_ proof: Data, fingerprint: Data, keys: [PairedKey]) -> Bool {
        let proof = Data(proof)
        guard proof.count == 16 + 32 + 32, let key = keys.first(where: { $0.id == proof.prefix(16) }) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(proof.suffix(32), authenticating: Data("farside-quic".utf8) + fingerprint + proof.dropFirst(16).prefix(32),
                                                      using: SymmetricKey(data: key.secret))
    }

    private static func mac(_ key: PairedKey, _ fingerprint: Data, _ number: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data("farside-quic".utf8) + fingerprint + number, using: SymmetricKey(data: key.secret)))
    }

    private static func options() -> NWProtocolQUIC.Options {
        let quic = NWProtocolQUIC.Options(alpn: [protocolName])
        quic.idleTimeout = 6_000
        quic.initialMaxData = 32 << 20
        quic.initialMaxStreamDataBidirectionalLocal = 16 << 20
        quic.initialMaxStreamDataBidirectionalRemote = 16 << 20
        quic.initialMaxStreamsBidirectional = 8
        return quic
    }

    static func listening(_ identity: sec_identity_t) -> NWParameters {
        let quic = options()
        sec_protocol_options_set_local_identity(quic.securityProtocolOptions, identity)
        let parameters = NWParameters(quic: quic)
        parameters.serviceClass = .interactiveVideo
        return parameters
    }

    /// Accepts the one certificate with this fingerprint, and no other.
    static func calling(_ fingerprint: Data, queue: DispatchQueue) -> NWParameters {
        let quic = options()
        sec_protocol_options_set_verify_block(quic.securityProtocolOptions, { _, trust, done in
            let chain = SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue()) as? [SecCertificate]
            done(chain?.first.map { Data(SHA256.hash(data: SecCertificateCopyData($0) as Data)) == fingerprint } ?? false)
        }, queue)
        let parameters = NWParameters(quic: quic)
        parameters.serviceClass = .interactiveVideo
        return parameters
    }
}

/// The helper's certificate and its private key.
public struct QuicIdentity: Codable, Sendable {
    let p12: Data
    let passphrase: String

    /// The SHA-256 of the certificate, and what Network needs to present it. Kept in memory, not in the keychain.
    func load() -> (identity: sec_identity_t, fingerprint: Data)? {
        var items: CFArray?
        let options = [kSecImportExportPassphrase: passphrase, kSecImportToMemoryOnly: true] as [CFString: Any]
        guard SecPKCS12Import(p12 as CFData, options as CFDictionary, &items) == errSecSuccess,
              let found = (items as? [[CFString: Any]])?.first?[kSecImportItemIdentity] else { return nil }
        let identity = found as! SecIdentity
        var certificate: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate, let made = sec_identity_create(identity) else { return nil }
        return (made, Data(SHA256.hash(data: SecCertificateCopyData(certificate) as Data)))
    }

    #if os(macOS)
    /// A new one, made with the `openssl` that comes with macOS. RSA, because an elliptic key from it cannot be read back.
    public static func make() -> QuicIdentity? {
        let folder = FileManager.default.temporaryDirectory.appending(path: "farside-\(UUID().uuidString)")
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: folder) }
        let passphrase = SymmetricKey(size: .bits128).withUnsafeBytes { $0.map { String(format: "%02x", $0) }.joined() }
        func openssl(_ arguments: [String]) -> Bool {
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/openssl")
            process.arguments = arguments
            process.currentDirectoryURL = folder
            process.environment = ["FARSIDE_PASS": passphrase]         // not on the command line, where others can read it
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return false }
            process.waitUntilExit()
            return process.terminationStatus == 0
        }
        guard openssl(["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "key.pem", "-out", "cert.pem", "-days", "7300", "-subj", "/CN=Farside Helper"]),
              openssl(["pkcs12", "-export", "-inkey", "key.pem", "-in", "cert.pem", "-out", "identity.p12", "-passout", "env:FARSIDE_PASS"]),
              let p12 = try? Data(contentsOf: folder.appending(path: "identity.p12")) else { return nil }
        return QuicIdentity(p12: p12, passphrase: passphrase)
    }
    #endif
}

/// What a connected device is reached through: one TCP connection, or a QUIC one with a stream for each kind of thing.
protocol Link: AnyObject, Sendable {
    /// `done` once the network has taken it. Without it nothing is waited for.
    func send(_ data: Data, done: (@Sendable () -> Void)?)
    func cancel()
}

extension NWConnection: Link {
    func send(_ data: Data, done: (@Sendable () -> Void)?) {
        send(content: data, completion: done.map { done in .contentProcessed { _ in done() } } ?? .idempotent)
    }
}

/// Everything runs on one queue. The first stream carries whatever has no stream of its own.
final class QuicLink: Link, @unchecked Sendable {
    let group: NWConnectionGroup
    private let queue: DispatchQueue
    var control: NWConnection?, video: NWConnection?, sound: NWConnection?
    private var others: [NWConnection] = []

    init(_ group: NWConnectionGroup, queue: DispatchQueue) { self.group = group; self.queue = queue }

    func hold(_ stream: NWConnection) { others.append(stream) }

    func send(_ data: Data, done: (@Sendable () -> Void)?) {
        let type = data.first.flatMap(MessageType.init)
        let stream = switch type {
        case .videoConfig, .videoFrame: video ?? control
        case .sound, .soundPacket: sound ?? control
        default: control
        }
        guard let stream else { return }
        // The goodbye is given a moment to leave before anyone closes the connection behind it.
        let after = type == .ended ? done.map { done in { @Sendable [queue] in queue.asyncAfter(deadline: .now() + 0.2, execute: done) } } : done
        stream.send(data, done: after)
    }

    func cancel() {
        others.forEach { $0.cancel() }
        others = []
        control = nil; video = nil; sound = nil
        group.cancel()
    }
}
