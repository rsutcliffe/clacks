import Foundation

/// Files waiting to go to a Mac: dropped on its screen, or sent to Farside from another app.
@MainActor final class Outbox {
    static let shared = Outbox()
    private(set) var files: [URL] = []

    func add(_ url: URL) { if !files.contains(url) { files.append(url) } }

    /// Gone, sent or not: the copy was only for this.
    func done(_ url: URL) {
        files.removeAll { $0 == url }
        try? FileManager.default.removeItem(at: url)
    }

    /// A copy of our own, under the name the Mac should see.
    nonisolated static func keep(_ url: URL, named suggested: String? = nil) -> URL? {
        var name = suggested ?? url.lastPathComponent
        if (name as NSString).pathExtension.isEmpty, !url.pathExtension.isEmpty { name += "." + url.pathExtension }
        let folder = FileManager.default.temporaryDirectory.appending(path: "outbox/\(UUID().uuidString)")
        let copy = folder.appending(path: name.replacingOccurrences(of: "/", with: "-"))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: copy)
            return copy
        } catch { return nil }
    }
}
