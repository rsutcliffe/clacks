import FileProvider
import Tunnel
import UniformTypeIdentifiers

/// The connection to one Mac, and the names of what has been seen on it.
actor MacLink {
    private let domain: String
    private var tunnel: SSHTunnel?
    private var opening: Task<SSHTunnel, any Error>?
    private var names: Names
    private let saved: URL?

    init(_ domain: String) {
        self.domain = domain
        saved = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.richardsutcliffe.farside")?.appending(path: "files-\(domain).json")
        names = Names(saved.flatMap { try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: $0)) } ?? [:])
    }

    func close() { tunnel?.close(); tunnel = nil }

    /// Makes sure of the connection first, and makes a new one if the old one has gone.
    func files() async throws -> MacFiles {
        if let old = tunnel {
            if (try? await old.run("true")) != nil { return MacFiles(old) }
            old.close()
            // Another request may have made a new one while this one was waiting. That one is left alone.
            if tunnel === old { tunnel = nil }
        }
        if let tunnel { return MacFiles(tunnel) }
        let opening = opening ?? Task { [domain] in
            guard let mac = try FilesMac.read(domain) else { throw NSFileProviderError(.notAuthenticated) }
            return try await mac.connect()
        }
        self.opening = opening
        defer { self.opening = nil }
        let made = try await opening.value
        tunnel = made
        return MacFiles(made)
    }

    private func keep() { if let saved { try? JSONEncoder().encode(names.paths).write(to: saved, options: .atomic) } }

    func path(_ id: NSFileProviderItemIdentifier) throws -> String {
        if id == .rootContainer { return "" }
        guard let path = names.path(id.rawValue) else { throw NSFileProviderError(.noSuchItem) }
        return path
    }
    func path(_ parent: NSFileProviderItemIdentifier, _ name: String) throws -> String {
        let folder = try path(parent)
        guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else { throw NSFileProviderError(.cannotSynchronize) }
        return folder.isEmpty ? name : folder + "/" + name
    }
    func identifier(_ path: String) -> NSFileProviderItemIdentifier {
        if path.isEmpty { return .rootContainer }
        let id = names.id(path)
        keep()
        return NSFileProviderItemIdentifier(id)
    }
    func moved(_ from: String, to: String) { names.move(from, to: to); keep() }
    func forget(_ id: NSFileProviderItemIdentifier) { names.forget(id.rawValue); keep() }

    func children(_ container: NSFileProviderItemIdentifier) async throws -> [Item] {
        let folder = try path(container)
        return try await files().list(folder).map { file in
            Item(identifier(folder.isEmpty ? file.name : folder + "/" + file.name), parent: container, file)
        }
    }

    func item(_ id: NSFileProviderItemIdentifier) async throws -> Item {
        if id == .rootContainer { return Item(id, parent: id, MacFile(name: "Home", isFolder: true, size: 0, modified: .distantPast)) }
        let path = try path(id)
        guard let file = try? await files().info(path) else { throw NSFileProviderError(.noSuchItem) }
        let parent = (path as NSString).deletingLastPathComponent
        return Item(id, parent: identifier(parent), MacFile(name: (path as NSString).lastPathComponent, isFolder: file.isFolder, size: file.size, modified: file.modified))
    }
}

final class Item: NSObject, NSFileProviderItem, @unchecked Sendable {       // nothing in it changes
    let itemIdentifier: NSFileProviderItemIdentifier, parentItemIdentifier: NSFileProviderItemIdentifier
    let filename: String, contentType: UTType, size: Int
    let contentModificationDate: Date?

    init(_ id: NSFileProviderItemIdentifier, parent: NSFileProviderItemIdentifier, _ file: MacFile) {
        itemIdentifier = id
        parentItemIdentifier = parent
        filename = file.name
        contentType = file.isFolder ? .folder : UTType(filenameExtension: (file.name as NSString).pathExtension) ?? .data
        size = file.size
        contentModificationDate = file.modified
    }

    var documentSize: NSNumber? { contentType == .folder ? nil : size as NSNumber }
    var capabilities: NSFileProviderItemCapabilities {
        let common: NSFileProviderItemCapabilities = [.allowsReading, .allowsRenaming, .allowsReparenting, .allowsTrashing, .allowsDeleting]
        if itemIdentifier == .rootContainer { return [.allowsReading, .allowsContentEnumerating, .allowsAddingSubItems] }
        return contentType == .folder ? common.union([.allowsContentEnumerating, .allowsAddingSubItems]) : common.union(.allowsWriting)
    }
    var itemVersion: NSFileProviderItemVersion {
        let mark = Data("\(size) \(contentModificationDate?.timeIntervalSince1970 ?? 0)".utf8)
        return NSFileProviderItemVersion(contentVersion: mark, metadataVersion: mark + Data((filename + parentItemIdentifier.rawValue).utf8))
    }
}
