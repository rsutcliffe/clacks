import Foundation
import Network
import Tunnel

/// What the Files extension needs to reach one Mac, written by the app when "Show in Files" is on.
/// It holds the password or keys, so it lives in the Keychain, in the group the app and extension share.
struct FilesMac: Codable, Equatable {
    var host: String, port: Int, username: String
    var otherHosts: [String]?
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
        let signIn = password.map(SSHTunnel.SignIn.password) ?? .keys(keys)
        var via: JumpHost?
        if let jumpHost, let jumpPort, let jumpUsername {
            via = JumpHost(host: jumpHost, port: jumpPort, username: jumpUsername, signIn: .keys(keys), known: jumpIdentity)
        }
        let target = if jumpHost == nil, let otherHosts, !otherHosts.isEmpty {
            await Self.firstReachable([host] + otherHosts, port: port) ?? host
        } else {
            host
        }
        do {
            return try await SSHTunnel.connect(host: target, port: port, username: username, signIn: signIn, known: identity, via: via)
        } catch TunnelError.changedHost where target != host {
            return try await SSHTunnel.connect(host: host, port: port, username: username, signIn: signIn, known: identity, via: via)
        }
    }

    /// Probes the saved host and any alternate addresses over TCP, giving `host` a 300ms head start.
    private static func firstReachable(_ hosts: [String], port: Int, headStart: Duration = .milliseconds(300),
                                       timeout: Duration = .milliseconds(2_500)) async -> String? {
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return nil }
        return await withTaskGroup(of: String?.self) { group in
            for (i, host) in hosts.enumerated() {
                group.addTask {
                    if i > 0 { try? await Task.sleep(for: headStart) }
                    return await answers(host, port) ? host : nil
                }
            }
            group.addTask { try? await Task.sleep(for: timeout); return "" }
            var found: String?
            var left = hosts.count
            for await next in group {
                if next == "" { break }
                if let next { found = next; break }
                left -= 1
                if left == 0 { break }
            }
            group.cancelAll()
            return found
        }
    }

    private static func answers(_ host: String, _ port: NWEndpoint.Port) async -> Bool {
        if Task.isCancelled { return false }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        let queue = DispatchQueue(label: "farside.files.reach")
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                nonisolated(unsafe) var done = false                // only touched on the queue
                connection.stateUpdateHandler = { state in
                    let answer: Bool
                    switch state {
                    case .ready: answer = true
                    case .failed, .waiting, .cancelled: answer = false
                    default: return
                    }
                    guard !done else { return }
                    done = true
                    connection.cancel()
                    continuation.resume(returning: answer)
                }
                connection.start(queue: queue)
            }
        } onCancel: { connection.cancel() }
    }
}
