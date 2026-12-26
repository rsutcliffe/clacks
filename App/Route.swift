import FastLink
import Foundation

/// How a Mac is reached just now. A Mac found by Bonjour is local without asking.
enum MacRoute: Equatable {
    case local, mesh, unreachable

    /// An address on a mesh network: NordVPN Meshnet or Tailscale, by name or by their 100.64 to 100.127 numbers.
    static func isMesh(_ host: String) -> Bool {
        let host = host.lowercased()
        if host.hasSuffix(".nord") || host.hasSuffix(".ts.net") { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { Int($0) }
        return parts.count == 4 && host.split(separator: ".").count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
    }

    static func meshAddresses(of computer: Computer) -> [String] { ([computer.host] + (computer.otherHosts ?? [])).filter(isMesh) }

    /// Every way to it, local ones first: Meshnet is for when those do not answer, whichever one was saved.
    static func addresses(of computer: Computer) -> [String] {
        let all = [computer.host] + (computer.otherHosts ?? [])
        return all.filter { !isMesh($0) } + all.filter(isMesh)
    }

    static func meshName(of computer: Computer) -> String {
        meshAddresses(of: computer).contains { $0.lowercased().hasSuffix(".ts.net") } ? "Tailscale" : "Meshnet"
    }

    /// Its local addresses are asked first. Nil behind a jump host, where this device cannot ask.
    static func find(_ computer: Computer, answers: @Sendable ([String], Int) async -> String? = { await Reach.first($0, port: $1) }) async -> MacRoute? {
        guard (computer.jumpHost ?? "").isEmpty else { return nil }
        let local = addresses(of: computer).filter { !isMesh($0) }
        let ports = [computer.isPaired ? Int(FastLinkInfo.port) : computer.screenSharingPort, computer.sshPort]
        for (hosts, route) in [(local, MacRoute.local), (meshAddresses(of: computer), .mesh)] where !hosts.isEmpty {
            for port in ports where await answers(hosts, port) != nil { return route }
        }
        return .unreachable
    }
}
