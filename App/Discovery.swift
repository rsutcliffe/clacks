import dnssd
import FastLink
import Foundation
import Network
import Observation

/// Macs that announce themselves on this network.
@MainActor @Observable final class Discovery {
    struct Found: Identifiable, Hashable { let name: String; let hasHelper: Bool, hasScreenSharing: Bool; var id: String { name } }

    private(set) var found: [Found] = []

    enum Status: String {
        case helperReady = "Helper ready", online = "Online", unseen = "Not seen here"
    }

    /// Nil when nothing can be said: nothing at all has been found, so the looking itself may not be working.
    static func status(of computer: Computer, in found: [Found]) -> Status? {
        guard !found.isEmpty else { return nil }
        let host = computer.host.lowercased()
        let match = found.first { $0.name == computer.name || host == $0.name.replacing(" ", with: "-").lowercased() + ".local" }
        guard let match else { return .unseen }
        return match.hasHelper ? .helperReady : .online
    }
    /// The person has not allowed this app to use the local network.
    private(set) var isBlocked = false
    @ObservationIgnored private var browsers: [NWBrowser] = []
    @ObservationIgnored private var names: [String: Set<String>] = [:]

    func start() {
        guard browsers.isEmpty else { return }
        for type in ["_rfb._tcp", FastLinkInfo.serviceType] {
            let parameters = NWParameters.tcp
            parameters.includePeerToPeer = UserDefaults.standard.bool(forKey: "directWireless")
            let browser = NWBrowser(for: .bonjour(type: type, domain: nil), using: parameters)
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                let seen = Set(results.compactMap { if case .service(let name, _, _, _) = $0.endpoint { name } else { nil } })
                MainActor.assumeIsolated { self?.update(type, seen) }
            }
            browser.stateUpdateHandler = { [weak self] state in
                // -65570 is "policy denied": Local Network is off for this app.
                let blocked = if case .waiting(.dns(-65570)) = state { true } else { false }
                MainActor.assumeIsolated { self?.isBlocked = blocked }
            }
            browser.start(queue: .main)
            browsers.append(browser)
        }
    }

    func stop() { browsers.forEach { $0.cancel() }; browsers = [] }

    private func update(_ type: String, _ seen: Set<String>) {
        names[type] = seen
        let helpers = names[FastLinkInfo.serviceType] ?? [], sharing = names["_rfb._tcp"] ?? []
        found = helpers.union(sharing).sorted().map { Found(name: $0, hasHelper: helpers.contains($0), hasScreenSharing: sharing.contains($0)) }
    }

    /// The Mac's own network name, such as "Studio.local", which stays right when its number changes.
    /// Not on the main actor: the callback below inherits where it is written, and the system runs it on another queue.
    nonisolated static func hostName(of found: Found) async -> String? {
        let type = found.hasScreenSharing ? "_rfb._tcp" : FastLinkInfo.serviceType
        let answer = AsyncStream.makeStream(of: String.self)
        let box = Unmanaged.passRetained(Box(answer.continuation))
        var service: DNSServiceRef?
        let status = DNSServiceResolve(&service, 0, 0, found.name, type, "local.", { _, _, _, error, _, host, _, _, _, context in
            guard error == kDNSServiceErr_NoError, let host, let context else { return }
            let name = String(cString: host)
            Unmanaged<Box>.fromOpaque(context).takeUnretainedValue().stream.yield(name.hasSuffix(".") ? String(name.dropLast()) : name)
        }, box.toOpaque())
        guard status == kDNSServiceErr_NoError, let service else { box.release(); return nil }
        let queue = DispatchQueue(label: "farside.resolve")
        DNSServiceSetDispatchQueue(service, queue)
        let timeout = Task { try? await Task.sleep(for: .seconds(4)); answer.continuation.finish() }
        var name: String?
        for await answer in answer.stream { name = answer; break }
        timeout.cancel()
        nonisolated(unsafe) let finished = service
        queue.async { DNSServiceRefDeallocate(finished); box.release() }
        return name
    }

    private final class Box: Sendable {
        let stream: AsyncStream<String>.Continuation
        init(_ stream: AsyncStream<String>.Continuation) { self.stream = stream }
    }
}
