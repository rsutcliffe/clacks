// fakemac: a pretend Mac for trying the app without touching a real one.
//   swift run fakemac [--port 5999] [--password-only] [--animate] [--size 3024x1964] [--fast] [--lan] [--locked]
// Sign in as "test" with the password "test". With --fast it also pairs and streams like the helper, and agrees
// to every pairing code by itself, so never use --lan with --fast on a network you do not trust.

import FakeMac
import FastLink
import Foundation

setlinebuf(stdout)
let arguments = CommandLine.arguments
func value(_ name: String) -> String? { arguments.firstIndex(of: name).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil } }

let size = (value("--size") ?? "3024x1964").split(separator: "x").compactMap { Int($0) }
guard size.count == 2 else { fatalError("--size needs a width and a height, such as 3024x1964") }
let desktop = FakeDesktop(width: size[0], height: size[1], animating: arguments.contains("--animate"))
desktop.onLog = { print($0) }

var options = FakeVNC.Options()
options.passwordOnly = arguments.contains("--password-only")
let vnc = try FakeVNC(desktop: desktop, options: options, port: UInt16(value("--port") ?? "5999")!, everywhere: arguments.contains("--lan"))
desktop.onDrop = { vnc.dropConnections() }
print("Screen Sharing on port \(try await vnc.start()), user test, password test")

@MainActor final class Fast {
    var keys: [PairedKey] = []
    var host: PairingHost?
    let server = FastServer(serviceName: "FakeMac") {
        let screen = FakeScreen(desktop: desktop)
        screen.locked = CommandLine.arguments.contains("--locked")
        screen.menus = FakeScreen.sampleMenus
        screen.apps = RunningApps(current: 1, all: [.init(id: 1, name: "Notes"), .init(id: 2, name: "Safari"), .init(id: 3, name: "Terminal")])
        screen.pictures = [1: FakeScreen.samplePicture(red: 0.9, green: 0.8, blue: 0.3), 2: FakeScreen.samplePicture(red: 0.2, green: 0.5, blue: 0.9)]
        screen.installed = ["Calculator", "Calendar", "Notes", "Preview", "Safari", "Terminal"].map { MacApplication(id: "com.example." + $0, name: $0) }
        screen.onLaunch = { print("open \($0)") }
        return screen
    }

    func pair() {
        let host = PairingHost()
        self.host = host
        host.onCode = { code in
            guard let code else { return }
            print("pairing code \(code), agreed")
            host.confirm(true, code: code)
        }
        host.onFinished = { [self] outcome in
            if case .paired(let key) = outcome { keys.append(key); server.start(keys: keys); print("paired") }
            Task { try? await Task.sleep(for: .seconds(1)); pair() }
        }
        do { try host.start() } catch { print("pairing could not start: \(error)") }
    }
}
let fast = Fast()
if arguments.contains("--fast") {
    fast.server.onStatus = { status in
        if status.framesPerSecond > 0 {
            print(String(format: "fast: %d fps, %.1f Mbps, encode %.1f ms, age %.1f ms", status.framesPerSecond, status.megabitsPerSecond, status.encodeMs, status.ageMs))
        }
    }
    fast.server.onProblem = { print($0) }
    fast.pair()
    print("Fast link pairing is open")
}
while true { try await Task.sleep(for: .seconds(3600)) }
