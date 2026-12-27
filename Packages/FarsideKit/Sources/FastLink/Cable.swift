import Foundation
import Network

/// A USB-C cable to a Mac shows up as one more network interface with a self-assigned address. iPadOS does not
/// offer it as a way out, so a connection has to be pinned to it.
public enum Cable {
    /// The interfaces that look like a cable: wired or USB ones ("en…", never en0, the wireless) holding a self-assigned address.
    static func interfaces(among addresses: [(name: String, host: String)]) -> Set<String> {
        Set(addresses.filter { $0.name.hasPrefix("en") && $0.name != "en0" && $0.host.hasPrefix("169.254.") }.map(\.name))
    }

    private static func addresses() -> [(name: String, host: String)] {
        var list: UnsafeMutablePointer<ifaddrs>?, found: [(name: String, host: String)] = []
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var next = list
        while let one = next?.pointee {
            next = one.ifa_next
            guard let address = one.ifa_addr, Int32(address.pointee.sa_family) == AF_INET else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            found.append((String(cString: one.ifa_name), String(decoding: host.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)))
        }
        return found
    }

    /// The paired Mac over a cable. Nil at once when there is no cable, so a connection without one is not held up.
    public static func find(key: PairedKey, timeout: Double = 1.5) async -> (endpoint: NWEndpoint, interface: NWInterface)? {
        let cables = interfaces(among: addresses())
        guard !cables.isEmpty else { return nil }
        let browser = NWBrowser(for: .bonjour(type: FastLinkInfo.serviceType, domain: nil), using: .tcp)
        let accepted = AsyncStream.makeStream(of: (NWEndpoint, NWInterface).self)
        let queue = DispatchQueue(label: "farside.cable")
        nonisolated(unsafe) var seen: Set<NWEndpoint> = []          // only touched on the queue
        browser.browseResultsChangedHandler = { results, _ in
            for result in results {
                guard let interface = result.interfaces.first(where: { cables.contains($0.name) }), seen.insert(result.endpoint).inserted else { continue }
                Task { if await FastClient.answers(result.endpoint, key: key, timeout: 1, through: interface) { accepted.continuation.yield((result.endpoint, interface)) } }
            }
        }
        browser.start(queue: queue)
        queue.asyncAfter(deadline: .now() + timeout) { accepted.continuation.finish() }
        defer { browser.cancel() }
        for await found in accepted.stream { return found }
        return nil
    }
}
