import Foundation
import RFB

public struct MacFile: Sendable, Equatable {
    public let name: String
    public let isFolder: Bool
    public let size: Int
    public let modified: Date
    public init(name: String, isFolder: Bool, size: Int, modified: Date) {
        self.name = name; self.isFolder = isFolder; self.size = size; self.modified = modified
    }
}

/// A file that a search turned up, and where it is from the home folder.
public struct MacFound: Sendable, Equatable {
    public let path: String
    public let file: MacFile
    public init(path: String, file: MacFile) { self.path = path; self.file = file }
}

/// The Mac's files, read and changed by ordinary commands over SSH. Paths are relative to `root`, the home folder.
public struct MacFiles: Sendable {
    private let tunnel: SSHTunnel
    private let rawRoot: String
    private let root: String, trashFolder: String
    private static let chunk = 768 * 1024           // below the most one command may answer with
    private static let commandLimit = 8 * 1024 * 1024

    public init(_ tunnel: SSHTunnel, root: String = "", trash: String? = nil) {
        self.tunnel = tunnel
        self.rawRoot = root
        self.root = root.isEmpty ? "\"$HOME\"" : Self.quoted(root)
        trashFolder = trash.map(Self.quoted) ?? "\"$HOME/.Trash\""
    }

    /// One word to the shell, whatever is in it.
    static func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    private func path(_ relative: String) -> String { relative.isEmpty ? root : root + "/" + Self.quoted(relative) }
    private func sftpPath(_ relative: String) -> String {
        if relative.isEmpty { return rawRoot.isEmpty ? "." : rawRoot }
        if rawRoot.isEmpty { return relative }
        return rawRoot.hasSuffix("/") ? rawRoot + relative : rawRoot + "/" + relative
    }

    private func withSFTP<T: Sendable>(
        _ operation: (SFTPClient) async throws -> T,
        fallback: () async throws -> T
    ) async throws -> T {
        let client: SFTPClient
        do {
            client = try await tunnel.sftp()
        } catch {
            return try await fallback()
        }
        do {
            return try await operation(client)
        } catch TunnelError.closed {
            await tunnel.invalidateSFTP(client)
            guard tunnel.isOpen else { throw TunnelError.closed }
            let retry: SFTPClient
            do {
                retry = try await tunnel.sftp()
            } catch {
                return try await fallback()
            }
            do {
                return try await operation(retry)
            } catch TunnelError.closed {
                await tunnel.invalidateSFTP(retry)
                guard tunnel.isOpen else { throw TunnelError.closed }
                return try await fallback()
            }
        }
    }

    // %p is the kind and permissions, %z the size, %m when it changed. A name may hold a new line but never a
    // slash, so a slash and a new line can only be the end of one file's entry.
    private static let format = "-exec /usr/bin/stat -L -f '%p/%z/%m/%N/' {} +"

    static func parse(_ output: Data) -> [MacFile] {
        String(decoding: output, as: UTF8.self).components(separatedBy: "/\n").compactMap { record in
            let parts = record.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count >= 4, let mode = Int(parts[0], radix: 8), let size = Int(parts[1]), let time = TimeInterval(parts[2]) else { return nil }
            let name = String(parts.last!)
            return name.isEmpty ? nil : MacFile(name: name, isFolder: mode & 0o170000 == 0o040000, size: size, modified: Date(timeIntervalSince1970: time))
        }
    }

    /// Hidden files are left out, as Finder leaves them.
    public func list(_ folder: String) async throws -> [MacFile] {
        try await withSFTP { client in
            try await client.list(sftpPath(folder))
        } fallback: {
            // A broken link makes find complain; that must not lose the rest of the folder.
            // `ls` first, so that a folder the Mac will not let this read is an error and not an empty one.
            let command = "cd \(path(folder)) && /bin/ls . >/dev/null && { /usr/bin/find . -mindepth 1 -maxdepth 1 ! -name '.*' \\( ! -type l -o -exec test -e {} \\; \\) \(Self.format) ; true; }"
            return Self.parse(try await tunnel.run(command, seconds: 30, limit: Self.commandLimit))
        }
    }

    /// Files under `root` whose name holds `words`, as the Mac's Spotlight knows them.
    public func search(_ words: String) async throws -> [MacFound] {
        // shortcut: the first 200 the Mac names, in no particular order; page them if that is ever too few.
        // Hidden files and Library go before the cut, so that they do not use it up. The first line is where this is.
        let command = "cd -P \(root) && /bin/echo \"$PWD\" && /usr/bin/mdfind -onlyin \"$PWD\" -name \(Self.quoted(words)) "
            + "| /usr/bin/grep -v -e '/\\.' | /usr/bin/grep -v -F \"$PWD/Library/\" | /usr/bin/head -n 200 | /usr/bin/tr '\\n' '\\0' "
            + "| /usr/bin/xargs -0 /usr/bin/stat -L -f '%p/%z/%m/%N/' 2>/dev/null; true"
        return Self.found(try await tunnel.run(command, seconds: 30, limit: Self.commandLimit))
    }

    static func found(_ output: Data) -> [MacFound] {
        let text = String(decoding: output, as: UTF8.self)
        guard let end = text.firstIndex(of: "\n") else { return [] }
        let home = String(text[..<end]) + "/"
        return text[text.index(after: end)...].components(separatedBy: "/\n").compactMap { record in
            let parts = record.split(separator: "/", maxSplits: 3, omittingEmptySubsequences: false)
            guard parts.count == 4, parts[3].hasPrefix(home), let file = parse(Data((record + "/\n").utf8)).first, !file.isFolder else { return nil }
            let path = String(parts[3].dropFirst(home.count))
            if path.hasPrefix("Library/") || path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { return nil }
            return MacFound(path: path, file: file)
        }
    }

    public func info(_ file: String) async throws -> MacFile? {
        try await withSFTP { client in
            do {
                return try await client.stat(sftpPath(file))
            } catch TunnelError.commandFailed(let code) where code == Int(SFTPClient.fxNoSuchFile) {
                return nil
            }
        } fallback: {
            try await infoFallback(file)
        }
    }

    private func infoFallback(_ file: String) async throws -> MacFile? {
        Self.parse(try await tunnel.run("/usr/bin/find \(path(file)) -maxdepth 0 \(Self.format)")).first
    }

    /// One command sends the whole file.
    public func download(_ file: String, to url: URL, progress: @Sendable (Int) -> Void = { _ in }) async throws {
        try await withSFTP { client in
            try await client.download(sftpPath(file), to: url, progress: progress)
        } fallback: {
            try await downloadFallback(file, to: url, progress: progress)
        }
    }

    private func downloadFallback(_ file: String, to url: URL, progress: @Sendable (Int) -> Void) async throws {
        do {
            try Data().write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            do {
                var done = 0
                guard let before = try await infoFallback(file)?.size else { throw TunnelError.commandFailed(1) }
                let stream = try await tunnel.converse("/bin/cat \(path(file))")
                defer { stream.close() }
                while let piece = try await Self.watched(stream, { try await Self.next(stream) }) {
                    try handle.write(contentsOf: piece)
                    done += piece.count
                    progress(done)
                }
                // The stream ends the same way when `cat` could not read, so the length is what tells.
                guard Self.isWhole(done, sizeBefore: before) else { throw TunnelError.commandFailed(1) }
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    /// A file still being written, such as a log, arrives longer than it was. Shorter means something was lost.
    static func isWhole(_ received: Int, sizeBefore: Int) -> Bool { received >= sizeBefore }

    /// Written beside the file and moved into place, so a lost connection never leaves half of one.
    public func upload(_ url: URL, to file: String, replacing: Bool) async throws {
        try await withSFTP { client in
            try await client.upload(url, to: sftpPath(file), replacing: replacing)
        } fallback: {
            try await uploadFallback(url, to: file, replacing: replacing)
        }
    }

    private func uploadFallback(_ url: URL, to file: String, replacing: Bool) async throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = Int(try handle.seekToEnd())
        try handle.seek(toOffset: 0)
        let part = path(file + ".farside-part")
        do {
            _ = try await tunnel.run(": > \(part)")
            if size > 0 {
                // `head` stops by itself after the last byte, so the end does not have to be signalled.
                let stream = try await tunnel.converse("/usr/bin/head -c \(size) > \(part)")
                defer { stream.close() }
                var sent = 0
                while sent < size, let piece = try handle.read(upToCount: min(Self.chunk, size - sent)), !piece.isEmpty {
                    try await Self.watched(stream) { await withCheckedContinuation { done in stream.write(piece) { done.resume() } } }
                    sent += piece.count
                }
                // The file got shorter while it was read. `head` would wait for bytes that are not coming.
                guard sent == size else { throw TunnelError.commandFailed(1) }
                _ = try await Self.watched(stream) { try await Self.next(stream) }      // it has finished writing
                guard try await infoFallback(file + ".farside-part")?.size == size else { throw TunnelError.commandFailed(1) }
            }
            let check = replacing ? "" : "[ ! -e \(path(file)) ] && "
            // Saving through a link changes the file it points to, and leaves the link.
            let to = path(file)
            _ = try await tunnel.run("\(check){ { [ -L \(to) ] && /bin/mv -f \(part) \"$(/bin/realpath \(to))\"; } || { [ ! -L \(to) ] && /bin/mv -f \(part) \(to); }; }")
        } catch {
            _ = try? await tunnel.run("/bin/rm -f \(part)")
            throw error
        }
    }

    /// The next bytes, or nil once the command has ended.
    private static func next(_ stream: any ByteTransport) async throws -> Data? {
        do { return try await stream.read() } catch RFBError.closed { return nil }
    }

    /// Closes the stream if a step takes a minute, or the work is called off, so that nothing waits for ever.
    private static func watched<T: Sendable>(_ stream: any ByteTransport, _ step: () async throws -> T) async throws -> T {
        let late = Task { try await Task.sleep(for: .seconds(60)); stream.close() }
        defer { late.cancel() }
        let result = try await withTaskCancellationHandler { try await step() } onCancel: { stream.close() }
        try Task.checkCancellation()
        return result
    }

    /// A small picture of a file, made by the Mac. Nil when the Mac can make none.
    public func thumbnail(_ file: String, size: Int) async throws -> Data? {
        let source = path(file), size = min(max(size, 16), 512)
        // `sips` does pictures directly. Quick Look renders other files to PNG, which `sips` then converts to JPEG.
        let command = "d=$(/usr/bin/mktemp -d) || exit 1; "
            + "/usr/bin/sips -s format jpeg -Z \(size) \(source) --out \"$d/t.jpg\" >/dev/null 2>&1; "
            + "if [ ! -s \"$d/t.jpg\" ]; then "
            + "/bin/rm -f \"$d/t.jpg\"; "
            + "/usr/bin/qlmanage -t -s \(size) -o \"$d\" \(source) >/dev/null 2>&1; "
            + "for f in \"$d\"/*.png; do [ -s \"$f\" ] && { /usr/bin/sips -s format jpeg -Z \(size) \"$f\" --out \"$d/t.jpg\" >/dev/null 2>&1; break; }; done; "
            + "fi; "
            + "[ -s \"$d/t.jpg\" ] && /bin/cat \"$d/t.jpg\"; "
            + "/bin/rm -rf \"$d\""
        let made = try await tunnel.run(command, seconds: 30, limit: Self.commandLimit)
        return made.isEmpty ? nil : made
    }

    public func makeFolder(_ folder: String) async throws {
        try await withSFTP { client in
            try await client.makeFolder(sftpPath(folder))
        } fallback: {
            _ = try await tunnel.run("/bin/mkdir \(path(folder))")
        }
    }

    /// Never over something already there.
    public func move(_ from: String, to: String) async throws {
        try await withSFTP { client in
            try await client.move(sftpPath(from), to: sftpPath(to))
        } fallback: {
            // A change of capitals only: the Mac says the new name exists, but it is the same file.
            _ = try await tunnel.run("{ [ ! -e \(path(to)) ] || [ \(path(from)) -ef \(path(to)) ]; } && /bin/mv \(path(from)) \(path(to))")
        }
    }

    /// To the Trash, never removed outright.
    public func trash(_ file: String) async throws {
        let name = (file as NSString).lastPathComponent
        _ = try await tunnel.run("/bin/mv \(path(file)) \(trashFolder)/\(Self.quoted(UUID().uuidString.prefix(8) + " " + name))")
    }
}
