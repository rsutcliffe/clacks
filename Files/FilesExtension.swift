import FileProvider
import Tunnel
import UniformTypeIdentifiers

/// Shows a Mac's home folder in the Files app.
final class FilesExtension: NSObject, NSFileProviderReplicatedExtension, NSFileProviderThumbnailing, @unchecked Sendable {
    private let mac: MacLink

    required init(domain: NSFileProviderDomain) {
        mac = MacLink(domain.identifier.rawValue)
        super.init()
    }

    func invalidate() { Task { await mac.close() } }

    /// Runs one piece of work and hands the system what came of it.
    private func work(_ total: Int64 = 1, _ body: @escaping @Sendable (MacLink, Progress) async throws -> Void,
                      failed: @escaping @Sendable (any Error) -> Void) -> Progress {
        let progress = Progress(totalUnitCount: total)
        let mac = mac
        let task = Task {
            do { try await body(mac, progress); progress.completedUnitCount = progress.totalUnitCount }
            catch { await mac.failed(error); failed(Self.spoken(error)) }
        }
        progress.cancellationHandler = { task.cancel() }
        return progress
    }

    /// The system only shows errors it knows.
    static func spoken(_ error: any Error) -> any Error {
        if error is NSFileProviderError || (error as NSError).domain == NSCocoaErrorDomain { return error }
        let code: NSFileProviderError.Code = switch error {
        case TunnelError.signInRefused, TunnelError.newHost, TunnelError.changedHost: .notAuthenticated
        case TunnelError.commandFailed: .cannotSynchronize
        default: .serverUnreachable
        }
        return NSFileProviderError(code, userInfo: [NSLocalizedFailureReasonErrorKey: error.localizedDescription])
    }

    func item(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest,
              completionHandler: @escaping (NSFileProviderItem?, (any Error)?) -> Void) -> Progress {
        nonisolated(unsafe) let done = completionHandler
        return work { mac, _ in done(try await mac.item(identifier), nil) } failed: { done(nil, $0) }
    }

    func fetchContents(for identifier: NSFileProviderItemIdentifier, version: NSFileProviderItemVersion?, request: NSFileProviderRequest,
                       completionHandler: @escaping (URL?, NSFileProviderItem?, (any Error)?) -> Void) -> Progress {
        nonisolated(unsafe) let done = completionHandler
        return work(100) { mac, progress in
            let item = try await mac.item(identifier)
            let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
            let size = max(1, item.size)
            try await mac.files().download(try await mac.path(identifier), to: url) { progress.completedUnitCount = Int64($0 * 99 / size) }
            done(url, item, nil)
        } failed: { done(nil, nil, $0) }
    }

    func createItem(basedOn template: NSFileProviderItem, fields: NSFileProviderItemFields, contents url: URL?,
                    options: NSFileProviderCreateItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, (any Error)?) -> Void) -> Progress {
        nonisolated(unsafe) let done = completionHandler
        nonisolated(unsafe) let template = template
        return work { mac, _ in
            let path = try await mac.path(template.parentItemIdentifier, template.filename)
            if template.contentType == .folder {
                try await mac.files().makeFolder(path)
            } else if let url {
                try await mac.files().upload(url, to: path, replacing: false)
            } else {
                // Offered again after a restore with nothing in it: there is nothing to send.
                return done(nil, [], false, nil)
            }
            done(try await mac.item(await mac.identifier(path)), [], false, nil)
        } failed: { done(nil, [], false, $0) }
    }

    func modifyItem(_ item: NSFileProviderItem, baseVersion: NSFileProviderItemVersion, changedFields: NSFileProviderItemFields, contents url: URL?,
                    options: NSFileProviderModifyItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, (any Error)?) -> Void) -> Progress {
        nonisolated(unsafe) let done = completionHandler
        nonisolated(unsafe) let item = item
        return work { mac, _ in
            let id = item.itemIdentifier
            var path = try await mac.path(id)
            if changedFields.contains(.parentItemIdentifier), item.parentItemIdentifier == .trashContainer {
                try await mac.files().trash(path)
                await mac.forget(id)
                return done(nil, [], false, nil)
            }
            if !changedFields.isDisjoint(with: [.filename, .parentItemIdentifier]) {
                let new = try await mac.path(item.parentItemIdentifier, item.filename)
                if new != path {
                    try await mac.files().move(path, to: new)
                    await mac.moved(path, to: new)
                    path = new
                }
            }
            if changedFields.contains(.contents), let url { try await mac.files().upload(url, to: path, replacing: true) }
            done(try await mac.item(id), [], false, nil)
        } failed: { done(nil, [], false, $0) }
    }

    func deleteItem(identifier: NSFileProviderItemIdentifier, baseVersion: NSFileProviderItemVersion, options: NSFileProviderDeleteItemOptions = [],
                    request: NSFileProviderRequest, completionHandler: @escaping ((any Error)?) -> Void) -> Progress {
        nonisolated(unsafe) let done = completionHandler
        return work { mac, _ in
            try await mac.files().trash(try await mac.path(identifier))       // the Mac's Trash, so it can be got back
            await mac.forget(identifier)
            done(nil)
        } failed: { done($0) }
    }

    func fetchThumbnails(for itemIdentifiers: [NSFileProviderItemIdentifier], requestedSize size: CGSize,
                         perThumbnailCompletionHandler: @escaping (NSFileProviderItemIdentifier, Data?, (any Error)?) -> Void,
                         completionHandler: @escaping ((any Error)?) -> Void) -> Progress {
        nonisolated(unsafe) let each = perThumbnailCompletionHandler
        nonisolated(unsafe) let done = completionHandler
        return work(Int64(itemIdentifiers.count)) { mac, progress in
            // Four at a time: each is a round trip to the Mac, and its SSH server limits how many run at once.
            try await withThrowingTaskGroup(of: Void.self) { group in
                for (index, id) in itemIdentifiers.enumerated() {
                    if index >= 4 { try await group.next(); progress.completedUnitCount += 1 }
                    group.addTask {
                        try Task.checkCancellation()
                        // One that cannot be made is left with its plain icon.
                        do { each(id, try await mac.files().thumbnail(try await mac.path(id), size: Int(max(size.width, size.height))), nil) }
                        catch { await mac.failed(error); each(id, nil, Self.spoken(error)) }
                    }
                }
                while try await group.next() != nil { progress.completedUnitCount += 1 }
            }
            done(nil)
        } failed: { done($0) }
    }

    func enumerator(for container: NSFileProviderItemIdentifier, request: NSFileProviderRequest) throws -> any NSFileProviderEnumerator {
        // The Mac's Trash is its own business.
        guard container != .trashContainer else { throw NSFileProviderError(.noSuchItem) }
        return FolderList(mac, container)
    }
}

/// One folder's contents. Nothing is watched: every visit asks the Mac again.
private final class FolderList: NSObject, NSFileProviderEnumerator, @unchecked Sendable {
    private let mac: MacLink, container: NSFileProviderItemIdentifier
    init(_ mac: MacLink, _ container: NSFileProviderItemIdentifier) { self.mac = mac; self.container = container }
    func invalidate() {}

    func enumerateItems(for observer: any NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        nonisolated(unsafe) let observer = observer
        let mac = mac, container = container
        Task {
            do {
                if container != .workingSet { observer.didEnumerate(try await mac.children(container)) }
                observer.finishEnumerating(upTo: nil)
            } catch {
                await mac.failed(error)
                observer.finishEnumeratingWithError(FilesExtension.spoken(error))
            }
        }
    }

    func enumerateChanges(for observer: any NSFileProviderChangeObserver, from anchor: NSFileProviderSyncAnchor) {
        observer.finishEnumeratingWithError(NSFileProviderError(.syncAnchorExpired))      // so that it lists again
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        completionHandler(NSFileProviderSyncAnchor(Data(UUID().uuidString.utf8)))
    }
}
