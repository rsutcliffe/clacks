import FastLink
import Foundation

/// How this Mac can be woken, as told to a paired iPad.
enum Waker {
    static func info() -> WakeInfo {
        func output(_ path: String, _ arguments: [String]) -> String {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(filePath: path)
            process.arguments = arguments
            process.standardOutput = pipe
            guard (try? process.run()) != nil else { return "" }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        }
        return WakeInfo.parse(ifconfig: output("/sbin/ifconfig", []), pmset: output("/usr/bin/pmset", ["-g"]),
                              ports: output(WakeInfo.portsCommand.path, [WakeInfo.portsCommand.argument]), current: current())
    }

    /// The address each connection uses now. `ifconfig` hides it from an app, and this does not.
    private static func current() -> [String: String] {
        var list: UnsafeMutablePointer<ifaddrs>?, found: [String: String] = [:]
        guard getifaddrs(&list) == 0 else { return found }
        defer { freeifaddrs(list) }
        for one in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let interface = one?.pointee, let address = interface.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK) else { continue }
            address.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { link in
                let start = UnsafeRawPointer(link) + 8 + Int(link.pointee.sdl_nlen)
                found[String(cString: interface.ifa_name)] = (0..<Int(link.pointee.sdl_alen))
                    .map { String(format: "%02x", start.load(fromByteOffset: $0, as: UInt8.self)) }.joined(separator: ":")
            }
        }
        return found
    }
}
