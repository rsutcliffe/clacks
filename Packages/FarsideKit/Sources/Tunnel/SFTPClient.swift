import Foundation
import RFB

/// Minimal SFTP v3 client running over an SSH `"sftp"` subsystem stream.
actor SFTPClient {
    private static let fxpInit: UInt8 = 1
    private static let fxpVersion: UInt8 = 2
    private static let fxpOpen: UInt8 = 3
    private static let fxpClose: UInt8 = 4
    private static let fxpRead: UInt8 = 5
    private static let fxpWrite: UInt8 = 6
    private static let fxpLstat: UInt8 = 7
    private static let fxpOpenDir: UInt8 = 11
    private static let fxpReadDir: UInt8 = 12
    private static let fxpRemove: UInt8 = 13
    private static let fxpMkdir: UInt8 = 14
    private static let fxpRealpath: UInt8 = 16
    private static let fxpStat: UInt8 = 17
    private static let fxpRename: UInt8 = 18
    private static let fxpReadlink: UInt8 = 19
    private static let fxpStatus: UInt8 = 101
    private static let fxpHandle: UInt8 = 102
    private static let fxpData: UInt8 = 103
    private static let fxpName: UInt8 = 104
    private static let fxpAttrs: UInt8 = 105
    private static let fxpExtended: UInt8 = 200

    static let fxOK: UInt32 = 0
    static let fxEOF: UInt32 = 1
    static let fxNoSuchFile: UInt32 = 2
    static let fxFailure: UInt32 = 4

    private static let fxfRead: UInt32 = 0x00000001
    private static let fxfWrite: UInt32 = 0x00000002
    private static let fxfCreat: UInt32 = 0x00000008
    private static let fxfTrunc: UInt32 = 0x00000010

    private static let chunkSize = 128 * 1024
    private static let maxPacketLength = 16 * 1024 * 1024
    private static let posixRenameExtension = "posix-rename@openssh.com"

    private let stream: any ByteTransport
    private var readBuffer = Data()
    private var readOffset = 0
    private var nextID: UInt32 = 1
    private var waiters: [UInt32: CheckedContinuation<(UInt8, Data), any Error>] = [:]
    private var readerTask: Task<Void, Never>?
    private var supportsPosixRename = false
    private(set) var isOpen = true

    private init(_ stream: any ByteTransport) {
        self.stream = stream
    }

    static func open(over tunnel: SSHTunnel) async throws -> SFTPClient {
        let stream = try await tunnel.openSubsystem("sftp")
        let client = SFTPClient(stream)
        let timeout = Task {
            try await Task.sleep(for: .seconds(15))
            await client.close()
        }
        defer { timeout.cancel() }
        do {
            try await client.handshake()
            return client
        } catch {
            await client.close()
            throw error
        }
    }

    private func handshake() async throws {
        var initPacket = Data(capacity: 9)
        initPacket.appendSFTPUInt32(5)
        initPacket.append(Self.fxpInit)
        initPacket.appendSFTPUInt32(3)
        try await writePacket(initPacket)

        let (type, payload) = try await readPacket()
        guard type == Self.fxpVersion else { throw TunnelError.closed }
        var reader = SFTPReader(payload)
        let version = try reader.readUInt32()
        guard version >= 3 else { throw TunnelError.closed }
        var extensions: [String: String] = [:]
        while reader.remaining > 0 {
            let name = try reader.readString()
            let value = try reader.readString()
            extensions[name] = value
        }
        supportsPosixRename = extensions[Self.posixRenameExtension] != nil
        readerTask = Task { [weak self] in
            await self?.readLoop()
        }
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        readerTask?.cancel()
        readerTask = nil
        failAll()
        stream.close()
    }

    func realpath(_ path: String) async throws -> String {
        var body = Data()
        body.appendSFTPString(path)
        let (type, payload) = try await request(type: Self.fxpRealpath, body: body)
        guard type == Self.fxpName else { try throwIfStatus(type, payload) }
        var reader = SFTPReader(payload)
        let count = try reader.readUInt32()
        guard count >= 1 else { throw TunnelError.closed }
        return try reader.readString()
    }

    func stat(_ path: String) async throws -> MacFile {
        var body = Data()
        body.appendSFTPString(path)
        let (type, payload) = try await request(type: Self.fxpStat, body: body)
        guard type == Self.fxpAttrs else { try throwIfStatus(type, payload) }
        var reader = SFTPReader(payload)
        let attrs = try reader.readAttrs()
        return attrs.macFile(named: Self.splitPath(path).name)
    }

    func lstat(_ path: String) async throws -> (isSymlink: Bool, file: MacFile) {
        var body = Data()
        body.appendSFTPString(path)
        let (type, payload) = try await request(type: Self.fxpLstat, body: body)
        guard type == Self.fxpAttrs else { try throwIfStatus(type, payload) }
        var reader = SFTPReader(payload)
        let attrs = try reader.readAttrs()
        return (attrs.isSymlink, attrs.macFile(named: Self.splitPath(path).name))
    }

    func list(_ dirPath: String) async throws -> [MacFile] {
        var openBody = Data()
        openBody.appendSFTPString(dirPath)
        let (openType, openPayload) = try await request(type: Self.fxpOpenDir, body: openBody)
        guard openType == Self.fxpHandle else { try throwIfStatus(openType, openPayload) }
        var handleReader = SFTPReader(openPayload)
        let handle = try handleReader.readBytes()

        var entries: [(name: String, attrs: SFTPAttrs)] = []
        do {
            while true {
                var body = Data()
                body.appendSFTPBytes(handle)
                let (type, payload) = try await request(type: Self.fxpReadDir, body: body)
                if type == Self.fxpStatus {
                    var statusReader = SFTPReader(payload)
                    let code = try statusReader.readUInt32()
                    if code == Self.fxEOF { break }
                    throw TunnelError.commandFailed(Int(code))
                }
                guard type == Self.fxpName else { throw TunnelError.closed }
                var reader = SFTPReader(payload)
                let count = try reader.readUInt32()
                guard count <= UInt32(reader.remaining / 12) else { throw TunnelError.closed }
                for _ in 0..<count {
                    let name = try reader.readString()
                    _ = try reader.readString() // longname
                    let attrs = try reader.readAttrs()
                    if !name.hasPrefix(".") {
                        entries.append((name, attrs))
                    }
                }
            }
        } catch {
            try? await closeHandle(handle)
            throw error
        }
        try? await closeHandle(handle)

        var files: [MacFile] = []
        files.reserveCapacity(entries.count)
        let prefix = dirPath.isEmpty || dirPath == "." ? "" : (dirPath.hasSuffix("/") ? dirPath : dirPath + "/")
        for entry in entries {
            if entry.attrs.isSymlink {
                do {
                    let target = try await stat(prefix + entry.name)
                    files.append(MacFile(name: entry.name, isFolder: target.isFolder, size: target.size, modified: target.modified))
                } catch is TunnelError {
                    // Broken or unreadable symlink: skip, matching MacFiles.list.
                    continue
                }
            } else {
                files.append(entry.attrs.macFile(named: entry.name))
            }
        }
        return files
    }

    func download(_ path: String, to url: URL, progress: @Sendable (Int) -> Void = { _ in }) async throws {
        var handle: Data?
        do {
            let opened = try await openFile(path, flags: Self.fxfRead)
            handle = opened
            try Data().write(to: url)
            let fileHandle = try FileHandle(forWritingTo: url)
            var fileOpen = true
            do {
                var offset: UInt64 = 0
                while let chunk = try await readChunk(opened, offset: offset, length: Self.chunkSize) {
                    if chunk.isEmpty { break }
                    try fileHandle.write(contentsOf: chunk)
                    offset += UInt64(chunk.count)
                    progress(Int(clamping: offset))
                }
                fileOpen = false
                try fileHandle.close()
            } catch {
                if fileOpen { try? fileHandle.close() }
                throw error
            }
            handle = nil
            try await closeHandle(opened)
        } catch {
            if let handle { try? await closeHandle(handle) }
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func upload(_ url: URL, to path: String, replacing: Bool) async throws {
        let localHandle = try FileHandle(forReadingFrom: url)
        defer { try? localHandle.close() }
        let size = Int(try localHandle.seekToEnd())
        try localHandle.seek(toOffset: 0)

        let destination: String
        do {
            let existing = try await lstat(path)
            guard replacing else { throw TunnelError.commandFailed(Int(Self.fxFailure)) }
            destination = existing.isSymlink ? try await realpath(path) : path
        } catch TunnelError.commandFailed(let code) where code == Int(Self.fxNoSuchFile) {
            destination = path
        }

        let part = destination + ".farside-part"
        let remoteHandle = try await openFile(part, flags: Self.fxfCreat | Self.fxfTrunc | Self.fxfWrite)
        var handleOpen = true
        do {
            var sent = 0
            var offset: UInt64 = 0
            while sent < size {
                guard let chunk = try localHandle.read(upToCount: min(Self.chunkSize, size - sent)), !chunk.isEmpty else {
                    throw TunnelError.commandFailed(1)
                }
                try await writeChunk(remoteHandle, offset: offset, data: chunk)
                offset += UInt64(chunk.count)
                sent += chunk.count
            }
            handleOpen = false
            try await closeHandle(remoteHandle)

            if replacing {
                try await replaceFile(part, to: destination)
            } else {
                try await rawRename(part, to: destination)
            }
        } catch {
            if handleOpen { try? await closeHandle(remoteHandle) }
            try? await remove(part)
            throw error
        }
    }

    func makeFolder(_ path: String) async throws {
        var body = Data()
        body.appendSFTPString(path)
        body.appendSFTPUInt32(0) // empty ATTRS
        let (type, payload) = try await request(type: Self.fxpMkdir, body: body)
        try expectOK(type, payload)
    }

    func move(_ from: String, to: String) async throws {
        do {
            let target = try await lstat(to)
            let fromSplit = Self.splitPath(from)
            let toSplit = Self.splitPath(to)
            guard fromSplit.name != toSplit.name,
                  fromSplit.name.caseInsensitiveCompare(toSplit.name) == .orderedSame else {
                throw TunnelError.commandFailed(Int(Self.fxFailure))
            }
            let fromParent = try await realpath(fromSplit.parent)
            let toParent = try await realpath(toSplit.parent)
            guard fromParent == toParent else {
                throw TunnelError.commandFailed(Int(Self.fxFailure))
            }
            let source = try await lstat(from)
            guard source.isSymlink == target.isSymlink else {
                throw TunnelError.commandFailed(Int(Self.fxFailure))
            }
            if source.isSymlink {
                guard try await readlink(from) == readlink(to) else {
                    throw TunnelError.commandFailed(Int(Self.fxFailure))
                }
            } else {
                // On case-insensitive APFS, `realpath` preserves the input casing of the last component,
                // so verify same parent + case-insensitive canonical path + matching metadata.
                let fromReal = try await realpath(from), toReal = try await realpath(to)
                guard fromReal.caseInsensitiveCompare(toReal) == .orderedSame,
                      source.file.isFolder == target.file.isFolder,
                      source.file.size == target.file.size,
                      source.file.modified == target.file.modified else {
                    throw TunnelError.commandFailed(Int(Self.fxFailure))
                }
            }
            try await caseRename(from, to: to)
        } catch TunnelError.commandFailed(let code) where code == Int(Self.fxNoSuchFile) {
            try await rawRename(from, to: to)
        }
    }

    // MARK: - Low-level SFTP operations

    private func openFile(_ path: String, flags: UInt32) async throws -> Data {
        var body = Data()
        body.appendSFTPString(path)
        body.appendSFTPUInt32(flags)
        body.appendSFTPUInt32(0) // empty ATTRS
        let (type, payload) = try await request(type: Self.fxpOpen, body: body)
        guard type == Self.fxpHandle else { try throwIfStatus(type, payload) }
        var reader = SFTPReader(payload)
        return try reader.readBytes()
    }

    private func readChunk(_ handle: Data, offset: UInt64, length: Int) async throws -> Data? {
        var body = Data()
        body.appendSFTPBytes(handle)
        body.appendSFTPUInt64(offset)
        body.appendSFTPUInt32(UInt32(length))
        let (type, payload) = try await request(type: Self.fxpRead, body: body)
        if type == Self.fxpStatus {
            var statusReader = SFTPReader(payload)
            let code = try statusReader.readUInt32()
            if code == Self.fxEOF { return nil }
            throw TunnelError.commandFailed(Int(code))
        }
        guard type == Self.fxpData else { throw TunnelError.closed }
        var reader = SFTPReader(payload)
        return try reader.readBytes()
    }

    private func writeChunk(_ handle: Data, offset: UInt64, data: Data) async throws {
        var body = Data(capacity: 16 + handle.count + data.count)
        body.appendSFTPBytes(handle)
        body.appendSFTPUInt64(offset)
        body.appendSFTPBytes(data)
        let (type, payload) = try await request(type: Self.fxpWrite, body: body)
        try expectOK(type, payload)
    }

    private func closeHandle(_ handle: Data) async throws {
        var body = Data()
        body.appendSFTPBytes(handle)
        let (type, payload) = try await request(type: Self.fxpClose, body: body)
        try expectOK(type, payload)
    }

    private func remove(_ path: String) async throws {
        var body = Data()
        body.appendSFTPString(path)
        let (type, payload) = try await request(type: Self.fxpRemove, body: body)
        try expectOK(type, payload)
    }

    private func readlink(_ path: String) async throws -> String {
        var body = Data()
        body.appendSFTPString(path)
        let (type, payload) = try await request(type: Self.fxpReadlink, body: body)
        guard type == Self.fxpName else { try throwIfStatus(type, payload) }
        var reader = SFTPReader(payload)
        let count = try reader.readUInt32()
        guard count >= 1 else { throw TunnelError.closed }
        return try reader.readString()
    }

    private func rawRename(_ from: String, to: String) async throws {
        var body = Data()
        body.appendSFTPString(from)
        body.appendSFTPString(to)
        let (type, payload) = try await request(type: Self.fxpRename, body: body)
        try expectOK(type, payload)
    }

    private func posixRename(_ from: String, to: String) async throws {
        var body = Data()
        body.appendSFTPString(Self.posixRenameExtension)
        body.appendSFTPString(from)
        body.appendSFTPString(to)
        let (type, payload) = try await request(type: Self.fxpExtended, body: body)
        try expectOK(type, payload)
    }

    private func replaceFile(_ from: String, to: String) async throws {
        if supportsPosixRename {
            try await posixRename(from, to: to)
            return
        }
        do {
            try await rawRename(from, to: to)
        } catch TunnelError.commandFailed {
            do {
                try await remove(to)
            } catch TunnelError.commandFailed(let code) where code == Int(Self.fxNoSuchFile) {
            }
            try await rawRename(from, to: to)
        }
    }

    private func caseRename(_ from: String, to: String) async throws {
        if supportsPosixRename {
            try await posixRename(from, to: to)
            return
        }
        let temp = from + ".farside-case-" + UUID().uuidString.prefix(8)
        try await rawRename(from, to: temp)
        do {
            try await rawRename(temp, to: to)
        } catch {
            try? await rawRename(temp, to: from)
            throw error
        }
    }

    // MARK: - Transport & framing

    private func request(type: UInt8, body: Data) async throws -> (UInt8, Data) {
        try Task.checkCancellation()
        guard isOpen else { throw TunnelError.closed }
        let id = nextID
        nextID &+= 1
        var frame = Data(capacity: 9 + body.count)
        frame.appendSFTPUInt32(UInt32(5 + body.count))
        frame.append(type)
        frame.appendSFTPUInt32(id)
        frame.append(body)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                if !isOpen {
                    cont.resume(throwing: TunnelError.closed)
                    return
                }
                waiters[id] = cont
                stream.write(frame) {}
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UInt32) {
        waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }

    private func writePacket(_ data: Data) async throws {
        guard isOpen else { throw TunnelError.closed }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
            if !isOpen {
                cont.resume(throwing: TunnelError.closed)
                return
            }
            stream.write(data) { cont.resume() }
        }
    }

    private func readLoop() async {
        while isOpen {
            do {
                let (type, payload) = try await readPacket()
                var reader = SFTPReader(payload)
                let id = try reader.readUInt32()
                let rest = Data(payload[reader.offset...])
                waiters.removeValue(forKey: id)?.resume(returning: (type, rest))
            } catch {
                break
            }
        }
        close()
    }

    private func readPacket() async throws -> (UInt8, Data) {
        let header = try await readExact(4)
        var headerReader = SFTPReader(header)
        let length = try headerReader.readUInt32()
        guard length >= 1, length <= UInt32(Self.maxPacketLength) else { throw TunnelError.closed }
        let packet = try await readExact(Int(length))
        let type = packet[packet.startIndex]
        let payload = Data(packet[packet.index(after: packet.startIndex)...])
        return (type, payload)
    }

    private func readExact(_ count: Int) async throws -> Data {
        while readBuffer.count - readOffset < count {
            let chunk: Data
            do {
                chunk = try await stream.read()
            } catch {
                throw TunnelError.closed
            }
            if chunk.isEmpty { throw TunnelError.closed }
            if readOffset > 0 && readOffset == readBuffer.count {
                readBuffer.removeAll(keepingCapacity: true)
                readOffset = 0
            } else if readOffset > 65_536 {
                readBuffer.removeFirst(readOffset)
                readOffset = 0
            }
            readBuffer.append(chunk)
        }
        let start = readBuffer.startIndex + readOffset
        let end = start + count
        readOffset += count
        return Data(readBuffer[start..<end])
    }

    private func failAll() {
        let pending = waiters
        waiters.removeAll()
        for cont in pending.values {
            cont.resume(throwing: TunnelError.closed)
        }
    }

    private func expectOK(_ type: UInt8, _ payload: Data) throws {
        guard type == Self.fxpStatus else { throw TunnelError.closed }
        var reader = SFTPReader(payload)
        let code = try reader.readUInt32()
        if code != Self.fxOK { throw TunnelError.commandFailed(Int(code)) }
    }

    private func throwIfStatus(_ type: UInt8, _ payload: Data) throws -> Never {
        guard type == Self.fxpStatus else { throw TunnelError.closed }
        var reader = SFTPReader(payload)
        let code = try reader.readUInt32()
        throw TunnelError.commandFailed(Int(code))
    }

    private static func splitPath(_ path: String) -> (parent: String, name: String) {
        let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        guard let slash = trimmed.lastIndex(of: "/") else { return (".", trimmed) }
        let parent = slash == trimmed.startIndex ? "/" : String(trimmed[..<slash])
        let name = String(trimmed[trimmed.index(after: slash)...])
        return (parent, name)
    }
}

private struct SFTPAttrs {
    let size: Int
    let permissions: UInt32
    let modified: Date
    let hasPermissions: Bool

    var isFolder: Bool { hasPermissions && (permissions & 0o170000 == 0o040000) }
    var isSymlink: Bool { hasPermissions && (permissions & 0o170000 == 0o120000) }

    func macFile(named name: String) -> MacFile {
        MacFile(name: name, isFolder: isFolder, size: size, modified: modified)
    }
}

private struct SFTPReader {
    private let data: Data
    private(set) var offset: Int

    init(_ data: Data) {
        self.data = data
        self.offset = data.startIndex
    }

    var remaining: Int { data.endIndex - offset }

    mutating func readUInt32() throws -> UInt32 {
        guard remaining >= 4 else { throw TunnelError.closed }
        let b0 = UInt32(data[offset]) << 24
        let b1 = UInt32(data[offset + 1]) << 16
        let b2 = UInt32(data[offset + 2]) << 8
        let b3 = UInt32(data[offset + 3])
        offset += 4
        return b0 | b1 | b2 | b3
    }

    mutating func readUInt64() throws -> UInt64 {
        let hi = UInt64(try readUInt32())
        let lo = UInt64(try readUInt32())
        return (hi << 32) | lo
    }

    mutating func readBytes() throws -> Data {
        let length = try readUInt32()
        guard length <= UInt32(remaining) else { throw TunnelError.closed }
        let count = Int(length)
        let slice = data[offset ..< offset + count]
        offset += count
        return Data(slice)
    }

    mutating func readString() throws -> String {
        String(decoding: try readBytes(), as: UTF8.self)
    }

    mutating func readAttrs() throws -> SFTPAttrs {
        let flags = try readUInt32()
        var size: UInt64 = 0
        var permissions: UInt32 = 0
        var mtime: UInt32 = 0
        if flags & 0x00000001 != 0 { size = try readUInt64() }
        if flags & 0x00000002 != 0 { _ = try readUInt32(); _ = try readUInt32() }
        if flags & 0x00000004 != 0 { permissions = try readUInt32() }
        if flags & 0x00000008 != 0 { _ = try readUInt32(); mtime = try readUInt32() }
        if flags & 0x80000000 != 0 {
            let extCount = try readUInt32()
            guard extCount <= UInt32(remaining / 8) else { throw TunnelError.closed }
            for _ in 0..<extCount {
                _ = try readBytes()
                _ = try readBytes()
            }
        }
        return SFTPAttrs(
            size: Int(clamping: size),
            permissions: permissions,
            modified: Date(timeIntervalSince1970: TimeInterval(mtime)),
            hasPermissions: flags & 0x00000004 != 0
        )
    }
}

private extension Data {
    mutating func appendSFTPUInt32(_ value: UInt32) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }

    mutating func appendSFTPUInt64(_ value: UInt64) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }

    mutating func appendSFTPBytes(_ bytes: Data) {
        appendSFTPUInt32(UInt32(bytes.count))
        append(bytes)
    }

    mutating func appendSFTPString(_ string: String) {
        appendSFTPBytes(Data(string.utf8))
    }
}
