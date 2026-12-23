import Foundation
import Tunnel

/// What the Files extension needs to reach one Mac, written by the app when "Show in Files" is on.
/// It holds the password or keys, so it lives in the Keychain, in the group the app and extension share.
struct FilesMac: Codable, Equatable {
    var host: String, port: Int, username: String
    var password: String?
    var key: Data?
    var hardwareKey: Data?
    var identity: HostIdentity
    var jumpHost: String?, jumpPort: Int?, jumpUsername: String?
    var jumpIdentity: HostIdentity?

    private static func account(_ id: String) -> String { "files-" + id }
    static func read(_ id: String) throws -> FilesMac? {
        try Keychain.read(account(id), shared: true).map { try JSONDecoder().decode(FilesMac.self, from: $0) }
    }
    static func write(_ mac: FilesMac?, _ id: String) throws { try Keychain.write(try mac.map { try JSONEncoder().encode($0) }, account(id), shared: true) }

    private var keys: [SSHKey] {
        [hardwareKey.flatMap { try? SSHKey.inHardware(rawRepresentation: $0) }, key.flatMap { try? SSHKey(rawRepresentation: $0) }].compactMap { $0 }
    }

    func connect() async throws -> SSHTunnel {
        var via: JumpHost?
        if let jumpHost, let jumpPort, let jumpUsername {
            via = JumpHost(host: jumpHost, port: jumpPort, username: jumpUsername, signIn: .keys(keys), known: jumpIdentity)
        }
        return try await SSHTunnel.connect(host: host, port: port, username: username, signIn: password.map(SSHTunnel.SignIn.password) ?? .keys(keys),
                                           known: identity, via: via)
    }
}
