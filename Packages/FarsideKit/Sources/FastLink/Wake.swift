import Foundation

/// What is needed to wake a Mac later, learnt while it is awake.
public struct WakeInfo: Equatable, Sendable {
    /// "aa:bb:cc:dd:ee:ff", one for each network connection in use.
    public var addresses: [String]
    /// Whether "Wake for network access" is on. Nil when the Mac did not say.
    public var wakes: Bool?
    public init(addresses: [String], wakes: Bool?) { self.addresses = addresses; self.wakes = wakes }

    /// The commands whose output `parse` reads.
    public static let portsCommand = (path: "/usr/sbin/networksetup", argument: "-listallhardwareports")
    /// What macOS 27.3 gives in place of an address it will not tell.
    static let hidden = "02:00:00:00:00:00"

    /// From what `ifconfig`, `pmset -g` and the list of hardware ports print on a Mac. A connection has the
    /// address it uses now, and on Wi-Fi a different one built in: a sleeping Mac may answer to either.
    /// `current` is what the system says each connection uses, for where `ifconfig` will not.
    public static func parse(ifconfig: String, pmset: String, ports: String = "", current: [String: String] = [:]) -> WakeInfo {
        var builtIn: [String: String] = [:], device = ""
        for line in ports.split(separator: "\n") {
            if line.hasPrefix("Device: ") { device = String(line.dropFirst(8)) }
            if line.hasPrefix("Ethernet Address: ") { builtIn[device] = String(line.dropFirst(18)) }
        }
        var found: [String] = [], name = "", ether: String?, hasAddress = false
        func keep() {
            guard name.hasPrefix("en"), hasAddress else { return }
            for address in [ether == hidden ? current[name] : ether ?? current[name], builtIn[name]].compactMap({ $0?.lowercased() })
            where address != hidden && WakeSignal.bytes(address) != nil && !found.contains(address) && found.count < 4 {
                found.append(address)
            }
        }
        for line in ifconfig.split(separator: "\n") {
            if let first = line.first, first != "\t", first != " " {
                keep()
                name = String(line.prefix { $0 != ":" }); ether = nil; hasAddress = false
            }
            let words = line.split(whereSeparator: \.isWhitespace)
            if words.count > 1, words[0] == "ether" { ether = String(words[1]) }
            if words.first == "inet" { hasAddress = true }
        }
        keep()
        let womp = pmset.split(separator: "\n").map { $0.split(whereSeparator: \.isWhitespace) }.first { $0.first == "womp" }
        return WakeInfo(addresses: found, wakes: womp.flatMap { $0.count > 1 ? $0[1] == "1" : nil })
    }

    func encode() -> Data {
        var data = Data([wakes.map { $0 ? 1 : 0 } ?? 2])
        addresses.compactMap(WakeSignal.bytes).forEach { data.append(contentsOf: $0) }
        return data
    }
    static func decode(_ data: Data) throws -> WakeInfo {
        guard let first = data.first, (data.count - 1) % 6 == 0, data.count <= 25 else { throw LinkError.truncated }
        return WakeInfo(addresses: WakeSignal.addresses(Data(data.dropFirst())).filter { $0 != hidden }, wakes: first == 2 ? nil : first == 1)
    }
}

/// The "magic packet" that wakes a sleeping Mac.
public enum WakeSignal {
    static func bytes(_ address: String) -> [UInt8]? {
        let parts = address.split(separator: ":").compactMap { UInt8($0, radix: 16) }
        return parts.count == 6 ? parts : nil
    }
    static func addresses(_ data: Data) -> [String] {
        let all = [UInt8](data)
        return stride(from: 0, to: all.count - 5, by: 6).map { i in all[i..<i + 6].map { String(format: "%02x", $0) }.joined(separator: ":") }
    }

    public static func packet(_ address: String) -> Data? {
        guard let mac = bytes(address) else { return nil }
        return Data(repeating: 0xFF, count: 6) + Data((0..<16).flatMap { _ in mac })
    }

    /// Sends to each host or broadcast address. Ones that cannot be reached are passed over.
    /// An iPad may only send to a single host. A Mac may also broadcast.
    public static func send(_ addresses: [String], to hosts: [String], port: UInt16 = 9) {
        let packets = addresses.compactMap(packet)
        guard !packets.isEmpty else { return }
        for host in hosts {
            var hints = addrinfo(), list: UnsafeMutablePointer<addrinfo>?
            hints.ai_family = AF_INET
            hints.ai_socktype = SOCK_DGRAM
            guard getaddrinfo(host, String(port), &hints, &list) == 0, let found = list else { continue }
            defer { freeaddrinfo(list) }
            let socket = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
            guard socket >= 0 else { continue }
            defer { close(socket) }
            var yes: Int32 = 1
            setsockopt(socket, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
            for packet in packets {
                _ = packet.withUnsafeBytes { sendto(socket, $0.baseAddress, $0.count, 0, found.pointee.ai_addr, found.pointee.ai_addrlen) }
            }
        }
    }
}
