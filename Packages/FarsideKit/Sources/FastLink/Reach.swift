import Foundation
import Network

/// The other ways to reach a Mac, such as its Tailscale number, and finding which one answers.
public enum Reach {
    static let most = 8

    /// Whether this can be a name or number to connect to, and nothing else.
    static func isAddress(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 253 && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || ".-:".contains($0)) }
    }
    static func encode(_ addresses: [String]) -> Data { Data(addresses.filter(isAddress).prefix(most).joined(separator: "\n").utf8) }
    static func decode(_ data: Data) throws -> [String] {
        guard data.count <= 2_048 else { throw LinkError.tooLarge }
        return Array(String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).filter(isAddress).prefix(most))
    }

    /// The first of these to accept a connection on the port. The first in the list is given a moment's start,
    /// so it is used whenever it works. Nil when none answers.
    public static func first(_ hosts: [String], port: Int, headStart: Duration = .milliseconds(300), timeout: Duration = .milliseconds(2_500)) async -> String? {
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return nil }
        return await withTaskGroup(of: String?.self) { group in
            for (i, host) in hosts.enumerated() {
                group.addTask {
                    if i > 0 { try? await Task.sleep(for: headStart) }
                    return await answers(host, port) ? host : nil
                }
            }
            group.addTask { try? await Task.sleep(for: timeout); return "" }        // the limit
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
        let queue = DispatchQueue(label: "farside.reach")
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

    #if os(macOS)
    /// This Mac's name on the local network and its numbers, Tailscale's included, with the name Tailscale gives it.
    public static func addresses() -> [String] {
        var found: [String] = []
        let name = ProcessInfo.processInfo.hostName
        if name.hasSuffix(".local") { found.append(name) }
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let list else { return found }
        defer { freeifaddrs(list) }
        for entry in sequence(first: list, next: { $0.pointee.ifa_next }) {
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, let address = entry.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            let interface = String(cString: entry.pointee.ifa_name)
            // Networks of virtual machines and the like lead nowhere from another device.
            guard interface.hasPrefix("en") || interface.hasPrefix("utun") else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let number = String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            guard !number.hasPrefix("169.254.") else { continue }
            found.append(number)
            // Tailscale numbers are 100.64 to 100.127.
            let parts = number.split(separator: ".").compactMap { Int($0) }
            if parts.count == 4, parts[0] == 100, (64...127).contains(parts[1]),
               getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NAMEREQD) == 0 {
                found.append(String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self))
            }
        }
        return found
    }
    #endif
}
