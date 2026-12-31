import FastLink
import Foundation

/// Learning how to wake a Mac, and waking others from it, with nothing installed on it.
extension SSHTunnel {
    public func wakeInfo() async throws -> WakeInfo {
        let out = String(decoding: try await run("/sbin/ifconfig; echo farside-pmset; /usr/bin/pmset -g; echo farside-pmset; \(WakeInfo.portsCommand.path) \(WakeInfo.portsCommand.argument)"), as: UTF8.self)
        let parts = out.components(separatedBy: "farside-pmset")
        return WakeInfo.parse(ifconfig: parts[0], pmset: parts.count > 1 ? parts[1] : "",
                              ports: parts.count > 2 ? parts[2] : "")
    }

    public func wake(_ addresses: [String]) async throws { _ = try await run(Self.wakeCommand(addresses, to: "255.255.255.255", port: 9)) }

    /// Perl comes with macOS. Only hex digits from the addresses reach the command.
    static func wakeCommand(_ addresses: [String], to host: String, port: UInt16) -> String {
        let script = #"socket(S,PF_INET,SOCK_DGRAM,17);setsockopt(S,SOL_SOCKET,SO_BROADCAST,1);for(@ARGV){send(S,chr(255)x6 . pack("H12",$_)x16,0,sockaddr_in(PORT,inet_aton("HOST")))}"#
            .replacingOccurrences(of: "PORT", with: String(port)).replacingOccurrences(of: "HOST", with: host)
        let macs = addresses.map { $0.filter(\.isHexDigit) }.filter { $0.count == 12 }
        return "/usr/bin/perl -MSocket -e '\(script)' \(macs.joined(separator: " "))"
    }
}
