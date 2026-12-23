import FastLink
import Foundation
import Tunnel
import UIKit

/// Installing Farside Helper on a Mac from this app.
@MainActor enum HelperSetup {
    /// Nil in a build made without scripts/package-helper.sh, which then offers no install.
    static let zip = Bundle.main.url(forResource: "FarsideHelper", withExtension: "zip").flatMap { try? Data(contentsOf: $0) }
    static let whatHappens = "Farside copies the helper to the Applications folder in your home folder on the Mac, opens it and pairs it with this device. On the Mac you then choose Allow, and allow Screen Recording and Accessibility."

    static func tunnel(to computer: Computer, password: String?) async throws -> SSHTunnel {
        let signIn: SSHTunnel.SignIn = computer.sshSignIn == .key ? .key(try Secrets.sshKey()) : .password(password ?? "")
        return try await SSHTunnel.connect(host: computer.host, port: computer.sshPort, username: computer.username, signIn: signIn, known: computer.identity)
    }

    /// Also pairs. A key the helper already holds is sent again, so an update asks nothing and a lost pairing comes back.
    static func install(over tunnel: SSHTunnel, for id: UUID) async throws {
        guard let zip else { return }
        let key = try Secrets.pairedKey(id) ?? PairedKey.make()
        try await HelperInstaller(tunnel).install(zip: zip, pairing: (key, UIDevice.current.name))
        try Secrets.setPairedKey(key, id)
    }
}
