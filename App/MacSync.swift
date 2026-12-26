import Foundation

/// Where the shared list is kept: the person's own iCloud, or a pretend one in tests.
protocol CloudStore: AnyObject {
    var dictionaryRepresentation: [String: Any] { get }
    func set(_ data: Data?, forKey key: String)
    @discardableResult func synchronize() -> Bool
}

extension NSUbiquitousKeyValueStore: CloudStore {}

/// What a Mac's card shares between devices. Passwords, keys and whom to trust never leave the device.
struct SharedMac: Codable, Equatable {
    var name, host, username: String
    var screenSharingPort, sshPort: Int
    var usesTunnel: Bool
    var sshSignIn: Computer.SSHSignIn
    var jumpHost: String?
    var otherHosts, hardwareAddresses: [String]?
    var wakesForNetwork: Bool?

    init(_ mac: Computer) {
        (name, host, username) = (mac.name, mac.host, mac.username)
        (screenSharingPort, sshPort, usesTunnel, sshSignIn) = (mac.screenSharingPort, mac.sshPort, mac.usesTunnel, mac.sshSignIn)
        (jumpHost, otherHosts, hardwareAddresses, wakesForNetwork) = (mac.jumpHost, mac.otherHosts, mac.hardwareAddresses, mac.wakesForNetwork)
    }

    /// Where a password would be sent.
    private var place: [String] { [host.lowercased(), "\(sshPort)", "\(screenSharingPort)", "\(usesTunnel)", jumpHost ?? ""] }

    /// The same machine, added by hand on two devices.
    func isSameMac(_ other: SharedMac) -> Bool {
        host.lowercased() == other.host.lowercased() && username == other.username && sshPort == other.sshPort && (jumpHost ?? "") == (other.jumpHost ?? "")
    }

    /// A change to where the Mac is drops the trust in it, so that no password goes there unasked.
    func apply(to mac: inout Computer) {
        if SharedMac(mac).place != place { (mac.identity, mac.jumpIdentity, mac.movedElsewhere) = (nil, nil, true) }
        (mac.name, mac.host, mac.username) = (name, host, username)
        (mac.screenSharingPort, mac.sshPort, mac.usesTunnel, mac.sshSignIn) = (screenSharingPort, sshPort, usesTunnel, sshSignIn)
        (mac.jumpHost, mac.otherHosts, mac.hardwareAddresses, mac.wakesForNetwork) = (jumpHost, otherHosts, hardwareAddresses, wakesForNetwork)
    }
}

enum MacSync {
    /// A removed Mac stays as an entry with nothing in it, so that a device that was away cannot bring it back.
    private struct Entry: Codable { var mac: SharedMac? }

    static func key(_ id: UUID) -> String { "mac-\(id.uuidString)" }
    static func data(_ mac: SharedMac?) -> Data? { try? JSONEncoder().encode(Entry(mac: mac)) }

    struct Merged {
        var computers: [Computer]
        var upload: [UUID: SharedMac] = [:]
        var removed: [Computer] = []
        /// Macs that take the id another device gave the same machine.
        var renamed: [(from: UUID, to: UUID)] = []
    }

    static func merge(_ local: [Computer], _ cloud: [String: Any]) -> Merged {
        var entries: [UUID: Entry] = [:]
        for (key, value) in cloud where key.hasPrefix("mac-") {
            // An entry this version cannot read is left alone: it is not a removal.
            guard let id = UUID(uuidString: String(key.dropFirst(4))), let data = value as? Data, let entry = try? JSONDecoder().decode(Entry.self, from: data),
                  entry.mac.map({ (1...65535).contains($0.sshPort) && (1...65535).contains($0.screenSharingPort) }) ?? true else { continue }
            entries[id] = entry
        }
        var merged = Merged(computers: local)
        let arriving = entries.compactMap { id, entry in entry.mac.map { (id: id, mac: $0) } }
            .filter { new in !local.contains { $0.id == new.id } }
            .sorted { ($0.mac.name, $0.id.uuidString) < ($1.mac.name, $1.id.uuidString) }
        for new in arriving {
            if let i = merged.computers.firstIndex(where: { entries[$0.id] == nil && SharedMac($0).isSameMac(new.mac) }) {
                merged.renamed.append((from: merged.computers[i].id, to: new.id))
                merged.computers[i].id = new.id
            } else {
                var mac = Computer(id: new.id)
                new.mac.apply(to: &mac)
                mac.movedElsewhere = nil        // nothing is saved for it here yet
                merged.computers.append(mac)
            }
        }
        merged.computers = merged.computers.compactMap { mac in
            guard let entry = entries[mac.id] else { merged.upload[mac.id] = SharedMac(mac); return mac }
            guard let shared = entry.mac else { merged.removed.append(mac); return nil }
            var mac = mac
            if SharedMac(mac) != shared { shared.apply(to: &mac) }
            return mac
        }
        return merged
    }
}
