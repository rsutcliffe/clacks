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
        return WakeInfo.parse(ifconfig: output("/sbin/ifconfig", []), pmset: output("/usr/bin/pmset", ["-g"]))
    }
}
