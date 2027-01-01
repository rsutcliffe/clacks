#if os(macOS)
import CoreGraphics
import FakeMac
import FastLink
import Foundation
import RFB
import Testing
@testable import Tunnel

/// Apple's own sshd, run as this user on a loopback port with throwaway keys.
private final class SSHServer {
    let folder = URL.temporaryDirectory.appending(path: "farside-sshd-\(UUID().uuidString)")
    let port = Int.random(in: 40_000...46_000)
    private let process = Process()

    init(accepting key: SSHKey, hostKeyFrom other: SSHServer? = nil, sftp: Bool = true) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let hostKey = folder.appending(path: "host")
        // Not waitUntilExit, which now and then never returns.
        let made = DispatchSemaphore(value: 0)
        _ = try Process.run(URL(filePath: "/usr/bin/ssh-keygen"), arguments: ["-q", "-t", "ed25519", "-N", "", "-f", hostKey.path]) { _ in made.signal() }
        made.wait()
        try Data((key.publicLine + "\n").utf8).write(to: folder.appending(path: "allowed"))
        let subsystem = sftp ? "Subsystem sftp /usr/libexec/sftp-server\n" : ""
        let configuration = """
        Port \(port)
        ListenAddress 127.0.0.1
        HostKey \(hostKey.path)
        AuthorizedKeysFile \(folder.path)/allowed
        PidFile none
        StrictModes no
        UsePAM no
        PasswordAuthentication no
        KbdInteractiveAuthentication no
        \(subsystem)
        """
        try Data(configuration.utf8).write(to: folder.appending(path: "config"))
        process.executableURL = URL(filePath: "/usr/sbin/sshd")
        process.arguments = ["-D", "-e", "-f", folder.appending(path: "config").path]
        process.standardError = try FileHandle(forWritingTo: { let log = folder.appending(path: "log"); FileManager.default.createFile(atPath: log.path, contents: nil); return log }())
        try process.run()
        Thread.sleep(forTimeInterval: 0.5)
    }

    var fingerprint: String {
        get throws {
            let pipe = Pipe(), show = Process()
            show.executableURL = URL(filePath: "/usr/bin/ssh-keygen")
            show.arguments = ["-lf", folder.appending(path: "host.pub").path]
            show.standardOutput = pipe
            try show.run()
            return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: " ").map(String.init)[1]
        }
    }
    var log: String { (try? String(contentsOf: folder.appending(path: "log"), encoding: .utf8)) ?? "" }
    deinit { process.terminate(); try? FileManager.default.removeItem(at: folder) }
}

private final class Pixels: @unchecked Sendable {
    private let lock = NSLock()
    private var screen: Framebuffer?, count = 0
    func add(_ e: RFBEvent) { lock.withLock { if case .screen(let s) = e { screen = s }; if case .updated = e { count += 1 } } }
    var updates: Int { lock.withLock { count } }
}

@Suite(.serialized, .timeLimit(.minutes(1))) struct TunnelTests {
    private func identity(_ server: SSHServer, _ key: SSHKey) async throws -> HostIdentity {
        do {
            _ = try await SSHTunnel.connect(host: "127.0.0.1", port: server.port, username: NSUserName(), signIn: .key(key), known: nil)
            throw TunnelError.closed
        } catch TunnelError.newHost(let found) { return found }
    }

    @Test func aShellHasATerminalThatCanBeResized() async throws {
        let key = SSHKey()
        let server = try SSHServer(accepting: key)
        let tunnel = try await SSHTunnel.connect(host: "127.0.0.1", port: server.port, username: NSUserName(), signIn: .key(key), known: try await identity(server, key))
        defer { tunnel.close() }

        // With no tmux to be found, the kept shell is an ordinary one.
        for command in [nil, SSHTunnel.keptShell(tmux: [])] {
            let shell = try await tunnel.shell(columns: 80, rows: 24, command: command)
            var seen = ""
            func expect(_ text: String) async throws {
                while !seen.contains(text) { seen += String(decoding: try await shell.read(), as: UTF8.self) }
            }
            shell.write(Data("echo clacks-$((40+2)); stty size\n".utf8))
            try await expect("clacks-42")
            try await expect("24 80")
            shell.resize(columns: 100, rows: 30)
            shell.write(Data("sleep 0.3; stty size\n".utf8))
            try await expect("30 100")
            shell.write(Data("exit\n".utf8))
            await #expect(throws: (any Error).self) { while true { _ = try await shell.read() } }
            #expect(shell.exited)
        }
    }

    @Test func theKeptShellLooksForTmuxFirst() {
        let command = SSHTunnel.keptShell(tmux: ["/a/tmux"])
        #expect(command == #"exec /bin/sh -c 'for t in /a/tmux; do [ -x "$t" ] && exec "$t" -u new -A -s clacks \; set mouse on; done; exec "${SHELL:-/bin/zsh}" -l'"#)
    }

    @Test func theSecondKeyIsTriedWhenTheFirstIsNotKnownThere() async throws {
        let key = SSHKey.ecdsa(), server = try SSHServer(accepting: key)
        let found = try await identity(server, key)
        let tunnel = try await SSHTunnel.connect(host: "127.0.0.1", port: server.port, username: NSUserName(), signIn: .keys([SSHKey.ecdsa(), key]), known: found)
        #expect(try await tunnel.run("echo hello") == Data("hello\n".utf8))
        tunnel.close()
    }

    @Test func aMacIsReachedThroughAJumpHost() async throws {
        let key = SSHKey(), jump = try SSHServer(accepting: key), mac = try SSHServer(accepting: key)
        let jumpFound = try await identity(jump, key), macFound = try await identity(mac, key)
        func through(_ jumpKnown: HostIdentity?, _ macKnown: HostIdentity?) async throws -> SSHTunnel {
            try await SSHTunnel.connect(host: "127.0.0.1", port: mac.port, username: NSUserName(), signIn: .key(key), known: macKnown,
                                        via: JumpHost(host: "127.0.0.1", port: jump.port, username: NSUserName(), signIn: .key(key), known: jumpKnown))
        }
        await #expect(throws: TunnelError.newJumpHost(jumpFound)) { _ = try await through(nil, nil) }
        await #expect(throws: TunnelError.newHost(macFound)) { _ = try await through(jumpFound, nil) }
        let tunnel = try await through(jumpFound, macFound)
        #expect(try await tunnel.run("echo hello") == Data("hello\n".utf8))
        #expect(mac.log.contains("Accepted publickey"))
        tunnel.close()
    }

    @Test func theMacsFilesAreListedMovedAndNeverOverwritten() async throws {
        let key = SSHKey(), server = try SSHServer(accepting: key)
        let tunnel = try await SSHTunnel.connect(host: "127.0.0.1", port: server.port, username: NSUserName(), signIn: .key(key), known: try await identity(server, key))
        defer { tunnel.close() }
        let root = server.folder.appending(path: "files"), bin = server.folder.appending(path: "bin")
        for folder in [root, bin] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let files = MacFiles(tunnel, root: root.path, trash: bin.path)

        let big = Data((0..<2_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let source = server.folder.appending(path: "source"), back = server.folder.appending(path: "back")
        try big.write(to: source)
        let awkward = "it's $(touch nope) `a`;.bin"
        try await files.makeFolder("a folder")
        try await files.upload(source, to: "a folder/\(awkward)", replacing: false)
        try await files.download("a folder/\(awkward)", to: back)
        #expect(try Data(contentsOf: back) == big)
        #expect(try await files.list("a folder").map(\.name) == [awkward])
        #expect(try await files.info("a folder")?.isFolder == true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["a folder"])

        try Data("keep".utf8).write(to: root.appending(path: "other"))
        await #expect(throws: (any Error).self) { try await files.move("a folder/\(awkward)", to: "other") }
        await #expect(throws: (any Error).self) { try await files.upload(source, to: "other", replacing: false) }
        #expect(try String(contentsOf: root.appending(path: "other"), encoding: .utf8) == "keep")
        #expect(try await files.list("").map(\.name).sorted() == ["a folder", "other"])

        // Only the capitals change, and nothing else is written over.
        try await files.move("other", to: "Other")
        #expect(try await files.list("").map(\.name).sorted() == ["Other", "a folder"])
        try await files.move("Other", to: "other")

        // Saving through a link changes what it points to.
        try FileManager.default.createSymbolicLink(at: root.appending(path: "link"), withDestinationURL: root.appending(path: "other"))
        try await files.upload(source, to: "link", replacing: true)
        #expect(try Data(contentsOf: root.appending(path: "other")) == big)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: root.appending(path: "link").path).hasSuffix("other"))
        try FileManager.default.removeItem(at: root.appending(path: "link"))

        // What cannot be read is an error, not something empty.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: root.appending(path: "other").path)
        await #expect(throws: (any Error).self) { try await files.download("other", to: back) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: root.appending(path: "other").path)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: root.appending(path: "a folder").path)
        await #expect(throws: (any Error).self) { _ = try await files.list("a folder") }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.appending(path: "a folder").path)

        try await files.trash("other")
        #expect(try FileManager.default.contentsOfDirectory(atPath: bin.path).count == 1)
        #expect(try await files.list("").map(\.name) == ["a folder"])

        // A new line in a name, and nothing at all in a file.
        let lines = "two\nlines\n"
        try Data().write(to: source)
        try await files.upload(source, to: lines, replacing: false)
        #expect(try await files.list("").map(\.name).sorted() == ["a folder", lines])
        #expect(try await files.info(lines)?.size == 0)
        try await files.download(lines, to: back)
        #expect(try Data(contentsOf: back).isEmpty)

        // The Mac makes a small picture of a picture.
        let picture = root.appending(path: "picture.png")
        try FileManager.default.copyItem(atPath: "/System/Library/CoreServices/DefaultDesktop.heic", toPath: picture.path)
        #expect((try await files.thumbnail("picture.png", size: 64))?.isEmpty == false)
    }

    @Test func sftpListsSpecialNamesSymlinksAndSkipsBrokenAndHidden() async throws {
        try await open { tunnel in
            let work = URL.temporaryDirectory.appending(path: "farside-sftp-list-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: work) }

            let files = MacFiles(tunnel, root: work.path)
            let names = ["hello world.txt", #"it's "quoted""#, "line1\nline2", "-rf"]
            for name in names {
                try Data(name.utf8).write(to: work.appending(path: name))
            }
            try Data("secret".utf8).write(to: work.appending(path: ".hidden"))
            try await files.makeFolder("sub")
            try FileManager.default.createSymbolicLink(at: work.appending(path: "file-link"), withDestinationURL: work.appending(path: "hello world.txt"))
            try FileManager.default.createSymbolicLink(at: work.appending(path: "dir-link"), withDestinationURL: work.appending(path: "sub"))
            try FileManager.default.createSymbolicLink(atPath: work.appending(path: "broken-link").path, withDestinationPath: "does-not-exist")

            let listed = try await files.list("")
            let byName = Dictionary(uniqueKeysWithValues: listed.map { ($0.name, $0) })
            #expect(Set(byName.keys) == Set(names + ["sub", "file-link", "dir-link"]))
            #expect(byName[".hidden"] == nil)
            #expect(byName["broken-link"] == nil)
            #expect(byName["file-link"]?.isFolder == false)
            #expect(byName["file-link"]?.size == "hello world.txt".utf8.count)
            #expect(byName["dir-link"]?.isFolder == true)
            #expect(byName["-rf"]?.size == "-rf".utf8.count)
        }
    }

    @Test func sftpInfoDownloadUploadReplaceMoveAndThumbnail() async throws {
        try await open { tunnel in
            let work = URL.temporaryDirectory.appending(path: "farside-sftp-ops-\(UUID().uuidString)")
            let remote = work.appending(path: "remote")
            let local = work.appending(path: "local")
            try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: work) }

            let files = MacFiles(tunnel, root: remote.path)
            try await files.makeFolder("docs")
            #expect(try await files.info("docs")?.isFolder == true)
            #expect(try await files.info("missing") == nil)

            let first = Data((0..<400_000).map { UInt8(truncatingIfNeeded: $0 &* 17) })
            let second = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 29 + 1) })
            let src = local.appending(path: "src.bin")
            let dst = local.appending(path: "dst.bin")

            try first.write(to: src)
            try await files.upload(src, to: "docs/data.bin", replacing: false)
            #expect(try await files.info("docs/data.bin")?.size == first.count)

            // Replace atomically overwrites existing file.
            try second.write(to: src)
            await #expect(throws: (any Error).self) { try await files.upload(src, to: "docs/data.bin", replacing: false) }
            try await files.upload(src, to: "docs/data.bin", replacing: true)
            #expect(try await files.info("docs/data.bin")?.size == second.count)

            // Download tracks progress and cleans up partial file on failure.
            final class Seen: @unchecked Sendable {
                private let lock = NSLock()
                var values: [Int] = []
                func add(_ n: Int) { lock.withLock { values.append(n) } }
            }
            let seen = Seen()
            try await files.download("docs/data.bin", to: dst) { seen.add($0) }
            #expect(try Data(contentsOf: dst) == second)
            #expect(seen.values.last == second.count)

            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: remote.appending(path: "docs/data.bin").path)
            await #expect(throws: (any Error).self) { try await files.download("docs/data.bin", to: dst) }
            #expect(!FileManager.default.fileExists(atPath: dst.path))
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: remote.appending(path: "docs/data.bin").path)

            // Move and case-only rename.
            try await files.move("docs/data.bin", to: "docs/moved.bin")
            #expect(try await files.info("docs/data.bin") == nil)
            #expect(try await files.info("docs/moved.bin")?.size == second.count)
            try await files.move("docs/moved.bin", to: "docs/Moved.bin")
            #expect(try await files.list("docs").map(\.name) == ["Moved.bin"])

            // Thumbnail always produces JPEG, including via qlmanage fallback.
            try FileManager.default.copyItem(atPath: "/System/Library/CoreServices/DefaultDesktop.heic", toPath: remote.appending(path: "photo.heic").path)
            let photoThumb = try #require(try await files.thumbnail("photo.heic", size: 64))
            #expect(photoThumb.starts(with: [0xFF, 0xD8, 0xFF]))

            let rtf = "{\\rtf1\\ansi Hello Clacks}"
            try Data(rtf.utf8).write(to: remote.appending(path: "note.rtf"))
            let docThumb = try #require(try await files.thumbnail("note.rtf", size: 128))
            #expect(docThumb.starts(with: [0xFF, 0xD8, 0xFF]))
        }
    }

    @Test func macFilesFallsBackToShellWhenSftpIsUnavailable() async throws {
        let key = SSHKey(), server = try SSHServer(accepting: key, sftp: false)
        let tunnel = try await SSHTunnel.connect(host: "127.0.0.1", port: server.port, username: NSUserName(), signIn: .key(key), known: try await identity(server, key))
        defer { tunnel.close() }

        let root = server.folder.appending(path: "fallback"), local = server.folder.appending(path: "local")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        let files = MacFiles(tunnel, root: root.path)

        let payload = Data("fallback content".utf8)
        let src = local.appending(path: "src.txt"), dst = local.appending(path: "dst.txt")
        try payload.write(to: src)
        try await files.makeFolder("sub")
        try await files.upload(src, to: "sub/item.txt", replacing: false)
        #expect(try await files.list("sub").map(\.name) == ["item.txt"])
        #expect(try await files.info("sub/item.txt")?.size == payload.count)
        try await files.download("sub/item.txt", to: dst)
        #expect(try Data(contentsOf: dst) == payload)
        try await files.move("sub/item.txt", to: "sub/Item.txt")
        #expect(try await files.list("sub").map(\.name) == ["Item.txt"])

        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: root.appending(path: "sub/Item.txt").path)
        await #expect(throws: (any Error).self) { try await files.download("sub/Item.txt", to: dst) }
        #expect(!FileManager.default.fileExists(atPath: dst.path))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: root.appending(path: "sub/Item.txt").path)
    }

    @Test func runRespectsConfigurableOutputLimit() async throws {
        let key = SSHKey(), server = try SSHServer(accepting: key)
        let tunnel = try await SSHTunnel.connect(host: "127.0.0.1", port: server.port, username: NSUserName(), signIn: .key(key), known: try await identity(server, key))
        defer { tunnel.close() }
        let data = Data(repeating: 0x41, count: 2048)
        #expect(try await tunnel.run("/bin/cat", input: data, limit: 2048) == data)
        await #expect(throws: (any Error).self) { _ = try await tunnel.run("/bin/cat", input: data, limit: 1024) }
    }

    @Test func screenSharingAndCommandsThroughTheTunnel() async throws {
        let key = SSHKey(), server = try SSHServer(accepting: key)
        let found = try await identity(server, key)
        #expect(try found.fingerprint == server.fingerprint)

        let tunnel = try await SSHTunnel.connect(host: "127.0.0.1", port: server.port, username: NSUserName(), signIn: .key(key), known: found)
        defer { tunnel.close() }
        // `cat` stands in for pbcopy and pbpaste, so the test leaves the real clipboard alone.
        let text = String(repeating: "Zoë €12 ", count: 20_000)
        #expect(try await tunnel.run("/bin/cat", input: Data(text.utf8)) == Data(text.utf8))
        await #expect(throws: TunnelError.commandFailed(3)) { _ = try await tunnel.run("exit 3") }

        let desktop = FakeDesktop(width: 1600, height: 1400), mac = try FakeVNC(desktop: desktop), pixels = Pixels()
        defer { mac.stop() }
        let port = Int(try await mac.start())
        let client = RFBClient(transport: try await tunnel.open(port: port), credentials: Credentials(username: "test", password: "test"), onEvent: pixels.add)
        let run = Task { try await client.run() }
        while pixels.updates == 0 { try await Task.sleep(for: .milliseconds(20)) }
        client.key(Keysym.character("k"), down: true)
        let end = Date.now + 5
        while desktop.typedText != "k" || pixels.updates < 2 { try #require(Date.now < end); try await Task.sleep(for: .milliseconds(20)) }
        tunnel.close()
        await #expect(throws: RFBError.closed) { try await run.value }
    }

    @Test func aChangedMacIsBlocked() async throws {
        let key = SSHKey(), server = try SSHServer(accepting: key), other = try SSHServer(accepting: key)
        let expected = try await identity(other, key), actual = try await identity(server, key)
        await #expect(throws: TunnelError.changedHost(actual)) {
            _ = try await SSHTunnel.connect(host: "127.0.0.1", port: server.port, username: NSUserName(), signIn: .key(key), known: expected)
        }
    }

    @Test func refusalsSayWhatWasWrong() async throws {
        let server = try SSHServer(accepting: SSHKey()), stranger = SSHKey()
        let known = try await identity(server, stranger)
        await #expect(throws: TunnelError.signInRefused(keyTried: true)) {
            _ = try await SSHTunnel.connect(host: "127.0.0.1", port: server.port, username: NSUserName(), signIn: .key(stranger), known: known)
        }
        await #expect(throws: TunnelError.signInRefused(keyTried: false)) {
            _ = try await SSHTunnel.connect(host: "127.0.0.1", port: server.port, username: NSUserName(), signIn: .password("not real"), known: known)
        }
        do { _ = try await SSHTunnel.connect(host: "127.0.0.1", port: 1, username: "x", signIn: .password("x"), known: nil); Issue.record("connected") } catch {
            guard case TunnelError.unreachable = error else { Issue.record("\(error)"); return }
        }
    }

    private func open(_ body: (SSHTunnel) async throws -> Void) async throws {
        let key = SSHKey(), server = try SSHServer(accepting: key)
        let tunnel = try await SSHTunnel.connect(host: "127.0.0.1", port: server.port, username: NSUserName(), signIn: .key(key), known: try await identity(server, key))
        defer { tunnel.close() }
        try await body(tunnel)
    }

    /// Reads this Mac's real sizes with the real script. It never changes one.
    @Test func theScriptListsARealMacsSizes() async throws {
        #expect(ScreenSizer.command.allSatisfy { !"\n\\!".contains($0) } && ScreenSizer.command.count { $0 == "'" } == 4)
        guard CGMainDisplayID() != 0, let mode = CGDisplayCopyDisplayMode(CGMainDisplayID()) else { return }
        try await open { tunnel in
            let sizer = try await ScreenSizer.open(tunnel), sizes = await sizer.sizes
            #expect(sizes.own == ScreenSize(width: mode.width, height: mode.height, pixelWidth: mode.pixelWidth))
            #expect(sizes.all.contains(sizes.own))
            await #expect(throws: TunnelError.sizesRefused) { _ = try await sizer.use(ScreenSize(width: 7, height: 7, pixelWidth: 7)) }
            let again = try await ScreenSizer.open(tunnel)          // ends the first script, then answers
            #expect(await again.sizes == sizes)
            await #expect(throws: (any Error).self) { _ = try await sizer.use(sizes.own) }
            again.close()
        }
    }

    @Test func sizesChangeOverSSHAndDamageIsRefused() async throws {
        try await open { tunnel in
            let pretend = #"/bin/bash -c 'echo own 1800 1169 3600; echo size 1280 800 2560; echo cover Other App; echo ready; while read a b c; do test -n "$a" && echo now $a $b $c; done'"#
            let sizer = try await ScreenSizer.open(tunnel, command: pretend), small = ScreenSize(width: 1280, height: 800, pixelWidth: 2560)
            #expect(try await sizer.use(small).now == small)
            #expect(await sizer.coveredBy == "Other App")
            for bad in ["exit 1", "echo hello; sleep 1", "echo own 1 2; echo ready", "echo ready"] {
                await #expect(throws: TunnelError.sizesRefused) { _ = try await ScreenSizer.open(tunnel, command: bad) }
            }
        }
    }

    @Test func theLockScreenIsReadFromWhatTheMacLists() throws {
        func listed(_ users: [[String: Any]]) throws -> Data { try PropertyListSerialization.data(fromPropertyList: ["IOConsoleUsers": users], format: .xml, options: 0) }
        let away: [String: Any] = ["kCGSSessionOnConsoleKey": false, "CGSSessionScreenIsLocked": true]
        #expect(SSHTunnel.screenLocked(try listed([away, ["kCGSSessionOnConsoleKey": true, "CGSSessionScreenIsLocked": true]])) == true)
        #expect(SSHTunnel.screenLocked(try listed([away, ["kCGSSessionOnConsoleKey": true]])) == false)
        #expect(SSHTunnel.screenLocked(try listed([away])) == nil)
        #expect(SSHTunnel.screenLocked(Data("nonsense".utf8)) == nil)
    }

    @Test func aWakeSignalIsSentFromTheMacOverSSH() async throws {
        let socket = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        defer { close(socket) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, length); return getsockname(socket, $0, &length) } }
        var limit = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        let port = UInt16(bigEndian: address.sin_port)
        try await open { tunnel in
            _ = try await tunnel.run(SSHTunnel.wakeCommand(["02:00:00:00:00:0a", "bad; rm"], to: "127.0.0.1", port: port))
            var packet = [UInt8](repeating: 0, count: 200)
            let count = recv(socket, &packet, packet.count, 0)
            #expect(count > 0 && Data(packet.prefix(max(count, 0))) == WakeSignal.packet("02:00:00:00:00:0a"))
            #expect(try await !tunnel.wakeInfo().addresses.isEmpty)
        }
    }

    /// A small signed app zipped the way the real helper is, installed into temporary folders. Nothing is opened.
    @Test func theHelperIsInstalledReplacedAndRemoved() async throws {
        let work = URL.temporaryDirectory.appending(path: "farside-install-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        func zip(_ content: String, identifier: String = HelperInstaller.identifier, signed: Bool = true,
                 build: Int = 1) throws -> Data {
            let app = work.appending(path: "\(UUID().uuidString)/Clacks Helper.app"), contents = app.appending(path: "Contents")
            try FileManager.default.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: contents.appending(path: "Resources"), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: URL(filePath: "/usr/bin/true"), to: contents.appending(path: "MacOS/Clacks Helper"))
            try Data(content.utf8).write(to: contents.appending(path: "Resources/version"))
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": identifier, "CFBundleExecutable": "Clacks Helper", "CFBundleVersion": "\(build)"],
                                               format: .xml, options: 0).write(to: contents.appending(path: "Info.plist"))
            func tool(_ path: String, _ arguments: [String]) throws {
                let done = DispatchSemaphore(value: 0)
                _ = try Process.run(URL(filePath: path), arguments: arguments) { _ in done.signal() }
                done.wait()
            }
            if signed { try tool("/usr/bin/codesign", ["--force", "--sign", "-", app.path]) }
            let out = work.appending(path: "\(UUID().uuidString).zip")
            try tool("/usr/bin/ditto", ["-c", "-k", "--norsrc", "--keepParent", app.path, out.path])
            return try Data(contentsOf: out)
        }
        try await open { tunnel in
            var installer = HelperInstaller(tunnel)
            installer.applications = work.appending(path: "My Applications").path
            installer.support = work.appending(path: "Support Folder").path
            installer.runs = false
            let version = work.appending(path: "My Applications/Clacks Helper.app/Contents/Resources/version")
            let key = PairedKey.make()

            try await installer.install(zip: try zip("one"), pairing: (key, "My iPad"))
            #expect(try String(contentsOf: version, encoding: .utf8) == "one")
            let support = work.appending(path: "Support Folder"), file = support.appending(path: PairingFile.name)
            #expect((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
            let taken = try #require(PairingFile.take(from: support))
            #expect(taken.key == key && taken.name == "My iPad" && !FileManager.default.fileExists(atPath: file.path))
            #expect(PairingFile.take(from: support) == nil)

            try await installer.install(zip: try zip("two"), pairing: nil)
            #expect(try String(contentsOf: version, encoding: .utf8) == "two")

            for bad in [Data("not a zip".utf8), try zip("three", signed: false), try zip("three", identifier: "com.example.other")] {
                await #expect(throws: HelperInstaller.Failure.self) { try await installer.install(zip: bad, pairing: nil) }
            }
            #expect(try String(contentsOf: version, encoding: .utf8) == "two")        // the old one still stands

            try await installer.install(zip: try zip("newest", build: 2_701_011_200), pairing: nil)
            await #expect(throws: HelperInstaller.Failure.newer) { try await installer.install(zip: try zip("stale", build: 2_612_281_126), pairing: nil) }
            #expect(try String(contentsOf: version, encoding: .utf8) == "newest")

            try Data("x".utf8).write(to: file)                                          // readable by others: not believed
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
            #expect(PairingFile.take(from: support) == nil)
        }
    }

    @Test func nothingBehindTheTunnelIsReported() async throws {
        let key = SSHKey(), server = try SSHServer(accepting: key)
        let tunnel = try await SSHTunnel.connect(host: "127.0.0.1", port: server.port, username: NSUserName(), signIn: .key(key), known: try await identity(server, key))
        defer { tunnel.close() }
        await #expect(throws: TunnelError.forwardRefused) { _ = try await tunnel.open(port: 1) }
    }
}
#endif

@Test func aSearchReplyKeepsOnlyFilesThatAreNotHidden() {
    let reply = """
    /Users/a b
    100644/5/100//Users/a b/Documents/tax 2025.pdf/
    40755/96/100//Users/a b/Documents/tax/
    100644/1/100//Users/a b/.cache/tax/
    100644/1/100//Users/a b/Library/tax.plist/
    100644/1/100//Users/other/tax/
    100644/7/100//Users/a b/two
    lines.txt/

    """
    let found = MacFiles.found(Data(reply.utf8))
    #expect(found.map(\.path) == ["Documents/tax 2025.pdf", "two\nlines.txt"])
    #expect(found.first?.file.name == "tax 2025.pdf" && found.first?.file.size == 5)
}
