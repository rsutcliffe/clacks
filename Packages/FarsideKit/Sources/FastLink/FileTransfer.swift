import Foundation

/// Where a file sent from the iPad ends up. It arrives in Downloads either way.
public enum FilePlace: UInt8, Sendable {
    case downloads, frontWindow, open
}

/// One file at a time, from the iPad into a folder on the Mac, in pieces so that typing is not held up.
enum FileTransfer {
    static let chunk = 256 * 1024
    static let limit: UInt64 = 4 * 1024 * 1024 * 1024

    /// Only ever a name, never a way to somewhere else, and never hidden.
    static func safeName(_ name: String) -> String {
        var clean = (name as NSString).lastPathComponent.replacingOccurrences(of: ":", with: "-").filter { !$0.isNewline && $0 != "\0" }
        while clean.hasPrefix(".") || clean.hasPrefix("/") { clean.removeFirst() }
        while clean.utf8.count > 200 { clean.removeFirst() }
        return clean.isEmpty ? "File" : clean
    }

    /// The first free one of "name", "name 2", "name 3" and so on. Nothing is ever written over.
    static func free(_ name: String, in folder: URL) -> URL {
        let ext = (name as NSString).pathExtension, stem = (name as NSString).deletingPathExtension
        var url = folder.appending(path: name), n = 1
        while FileManager.default.fileExists(atPath: url.path) {
            n += 1
            url = folder.appending(path: ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
        }
        return url
    }

    /// The Mac's end of one file. Nothing but a finished file is left behind.
    final class Incoming {
        let id: UInt32
        private let size: UInt64, name: String, folder: URL, part: URL, handle: FileHandle
        private var written: UInt64 = 0, isOpen = true

        init?(id: UInt32, size: UInt64, name: String, folder: URL) {
            self.id = id; self.size = size; self.folder = folder
            self.name = FileTransfer.safeName(name)
            // A helper that was stopped part way leaves its half behind. It is cleared away here.
            for old in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where old.hasPrefix(".farside-") && old.hasSuffix(".part") {
                try? FileManager.default.removeItem(at: folder.appending(path: old))
            }
            part = folder.appending(path: ".farside-\(UUID().uuidString).part")
            guard size <= FileTransfer.limit, FileManager.default.createFile(atPath: part.path, contents: nil),
                  let handle = try? FileHandle(forWritingTo: part) else { return nil }
            self.handle = handle
        }

        func add(_ data: Data) -> Bool {
            written += UInt64(data.count)
            guard isOpen, written <= size, (try? handle.write(contentsOf: data)) != nil else { discard(); return false }
            return true
        }

        /// The name it was saved under, or nil if it did not all arrive.
        func finish() -> String? {
            guard isOpen, written == size else { discard(); return nil }
            try? handle.close()
            isOpen = false
            let to = FileTransfer.free(name, in: folder)
            do { try FileManager.default.moveItem(at: part, to: to) } catch { try? FileManager.default.removeItem(at: part); return nil }
            return to.lastPathComponent
        }

        func discard() {
            guard isOpen else { return }
            isOpen = false
            try? handle.close()
            try? FileManager.default.removeItem(at: part)
        }
    }
}
