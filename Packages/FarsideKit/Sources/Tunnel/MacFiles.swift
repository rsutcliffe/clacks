import Foundation

public struct MacFile: Sendable, Equatable {
    public let name: String
    public let isFolder: Bool
    public let size: Int
    public let modified: Date
    public init(name: String, isFolder: Bool, size: Int, modified: Date) {
        self.name = name; self.isFolder = isFolder; self.size = size; self.modified = modified
    }
}

/// The Mac's files, read and changed by ordinary commands over SSH. Paths are relative to `root`, the home folder.
public struct MacFiles: Sendable {
    private let tunnel: SSHTunnel
    private let root: String, trashFolder: String
    private static let chunk = 768 * 1024           // below the most one command may answer with

    public init(_ tunnel: SSHTunnel, root: String = "", trash: String? = nil) {
        self.tunnel = tunnel
        self.root = root.isEmpty ? "\"$HOME\"" : Self.quoted(root)
        trashFolder = trash.map(Self.quoted) ?? "\"$HOME/.Trash\""
    }

    /// One word to the shell, whatever is in it.
    static func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    private func path(_ relative: String) -> String { relative.isEmpty ? root : root + "/" + Self.quoted(relative) }

    // %p is the kind and permissions, %z the size, %m when it changed. A slash cannot be part of a name.
    private static let format = "-exec /usr/bin/stat -L -f '%p/%z/%m/%N' {} +"

    static func parse(_ output: Data) -> [MacFile] {
        String(decoding: output, as: UTF8.self).split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count >= 4, let mode = Int(parts[0], radix: 8), let size = Int(parts[1]), let time = TimeInterval(parts[2]) else { return nil }
            let name = String(parts.last!)
            return name.isEmpty ? nil : MacFile(name: name, isFolder: mode & 0o170000 == 0o040000, size: size, modified: Date(timeIntervalSince1970: time))
        }
    }

    /// Hidden files are left out, as Finder leaves them.
    public func list(_ folder: String) async throws -> [MacFile] {
        // A broken link makes find complain; that must not lose the rest of the folder.
        // `ls` first, so that a folder the Mac will not let this read is an error and not an empty one.
        let command = "cd \(path(folder)) && /bin/ls . >/dev/null && { /usr/bin/find . -mindepth 1 -maxdepth 1 ! -name '.*' \\( ! -type l -o -exec test -e {} \\; \\) \(Self.format) ; true; }"
        return Self.parse(try await tunnel.run(command, seconds: 30))
    }

    public func info(_ file: String) async throws -> MacFile? {
        Self.parse(try await tunnel.run("/usr/bin/find \(path(file)) -maxdepth 0 \(Self.format)")).first
    }

    public func download(_ file: String, to url: URL, progress: @Sendable (Int) -> Void = { _ in }) async throws {
        try Data().write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var done = 0
        while true {
            try Task.checkCancellation()
            let piece = try await tunnel.run("/usr/bin/tail -c +\(done + 1) \(path(file)) | /usr/bin/head -c \(Self.chunk)", seconds: 60)
            try handle.write(contentsOf: piece)
            done += piece.count
            progress(done)
            if piece.count < Self.chunk { break }
        }
        // A pipe reports success even when `tail` could not read, so the length is what tells.
        guard try await info(file)?.size == done else { throw TunnelError.commandFailed(1) }
    }

    /// Written beside the file and moved into place, so a lost connection never leaves half of one.
    public func upload(_ url: URL, to file: String, replacing: Bool) async throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let part = path(file + ".farside-part")
        do {
            _ = try await tunnel.run(": > \(part)")
            while let piece = try handle.read(upToCount: Self.chunk), !piece.isEmpty {
                try Task.checkCancellation()
                _ = try await tunnel.run("/bin/cat >> \(part)", input: piece, seconds: 60)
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

    public func makeFolder(_ folder: String) async throws { _ = try await tunnel.run("/bin/mkdir \(path(folder))") }

    /// Never over something already there.
    public func move(_ from: String, to: String) async throws {
        // A change of capitals only: the Mac says the new name exists, but it is the same file.
        _ = try await tunnel.run("{ [ ! -e \(path(to)) ] || [ \(path(from)) -ef \(path(to)) ]; } && /bin/mv \(path(from)) \(path(to))")
    }

    /// To the Trash, never removed outright.
    public func trash(_ file: String) async throws {
        let name = (file as NSString).lastPathComponent
        _ = try await tunnel.run("/bin/mv \(path(file)) \(trashFolder)/\(Self.quoted(UUID().uuidString.prefix(8) + " " + name))")
    }
}
