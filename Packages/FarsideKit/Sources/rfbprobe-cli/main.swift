// Asks a Mac's Screen Sharing what it does with Tight and continuous updates.
//     swift run --package-path Packages/FarsideKit rfbprobe <address> <account name>
import Foundation
import Network
import RFB

let arguments = CommandLine.arguments
guard arguments.count == 3 else { print("usage: rfbprobe <address> <account name>"); exit(64) }
guard let typed = getpass("Password for \(arguments[2]) on \(arguments[1]): ") else { exit(1) }
let password = String(cString: typed)
do {
    let transport = try await TCPTransport.connect(to: .hostPort(host: .init(arguments[1]), port: 5900))
    let found = try await RFBClient(transport: transport, credentials: Credentials(username: arguments[2], password: password), onEvent: { _ in }).probe()
    print("First picture encoding: \(found.encoding)\(found.usesTight ? " (Tight)" : "")")
    print("Continuous updates: \(found.continuousUpdates ? "yes" : "no")")
    print("Fences: \(found.fences ? "yes" : "no")")
} catch {
    print("Failed: \(error.localizedDescription)")
    exit(1)
}
