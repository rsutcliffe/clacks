import Foundation

/// The system knows an item by a name that must not change when the file is renamed. This keeps which is which.
struct Names {
    private(set) var paths: [String: String]
    init(_ paths: [String: String] = [:]) { self.paths = paths }

    func path(_ id: String) -> String? { paths[id] }
    mutating func id(_ path: String) -> String {
        if let found = paths.first(where: { $0.value == path })?.key { return found }
        let id = UUID().uuidString
        paths[id] = path
        return id
    }
    /// A folder takes what is inside it along.
    mutating func move(_ from: String, to: String) {
        for (id, path) in paths where path == from || path.hasPrefix(from + "/") { paths[id] = to + path.dropFirst(from.count) }
    }
    mutating func forget(_ id: String) {
        guard let gone = paths[id] else { return }
        paths = paths.filter { $0.value != gone && !$0.value.hasPrefix(gone + "/") }
    }
}
