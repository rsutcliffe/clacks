import Foundation
import Tunnel
#if os(iOS) && !targetEnvironment(macCatalyst)
import FileProvider
#endif

/// Puts a Mac in the Files app, or takes it out.
@MainActor enum FilesShare {
    /// Files is offered on iPad and iPhone only, and only through the tunnel, to a Mac already trusted.
    static var isOffered: Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        true
        #else
        false
        #endif
    }

    static func details(of computer: Computer) throws -> FilesMac? {
        guard computer.showsInFiles == true, computer.usesTunnel, let identity = computer.identity, !computer.username.isEmpty else { return nil }
        var mac = FilesMac(host: computer.host, port: computer.sshPort, username: computer.username, identity: identity)
        let otherHosts = MacRoute.addresses(of: computer).filter { $0 != computer.host }
        mac.otherHosts = otherHosts.isEmpty ? nil : otherHosts
        let jump = (computer.jumpHost ?? "").isEmpty ? nil : computer.jump
        mac.jumpHost = jump?.host
        mac.jumpPort = jump?.port
        mac.jumpUsername = jump?.username
        mac.jumpIdentity = computer.jumpIdentity
        if computer.sshSignIn == .password {
            guard let password = try Secrets.password(computer.id) else { return nil }
            mac.password = password
        }
        if computer.sshSignIn == .key || jump != nil {
            for key in try Secrets.sshKeys() { if key.isInHardware { mac.hardwareKey = key.rawRepresentation } else { mac.key = key.rawRepresentation } }
        }
        return mac
    }

    static func update(_ computer: Computer) async throws {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        let id = computer.id.uuidString
        let domain = NSFileProviderDomain(identifier: NSFileProviderDomainIdentifier(id), displayName: computer.name)
        guard let mac = try details(of: computer) else { return try await remove(computer) }
        try FilesMac.write(mac, id)
        try await NSFileProviderManager.add(domain)
        #endif
    }

    static func remove(_ computer: Computer) async throws {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        let id = computer.id.uuidString
        try FilesMac.write(nil, id)
        for domain in try await NSFileProviderManager.domains() where domain.identifier.rawValue == id {
            try await NSFileProviderManager.remove(domain)
        }
        #endif
    }
}
