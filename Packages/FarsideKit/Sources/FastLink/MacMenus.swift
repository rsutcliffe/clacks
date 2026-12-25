import Foundation

/// The menus of the app at the front of the Mac: its name and its menus' titles. The Apple menu is left out.
public struct MacMenuBar: Codable, Equatable, Sendable {
    public var app: String
    public var titles: [String]
    public init(app: String, titles: [String]) { self.app = app; self.titles = titles }
}

/// One line of a menu. A line with no title is a separator.
public struct MacMenuItem: Codable, Equatable, Sendable {
    public var title: String
    public var enabled, marked, hasSubmenu: Bool
    /// As the Mac writes it, to show and never to act on.
    public var shortcut: String
    public init(_ title: String, enabled: Bool = true, marked: Bool = false, hasSubmenu: Bool = false, shortcut: String = "") {
        self.title = title; self.enabled = enabled; self.marked = marked; self.hasSubmenu = hasSubmenu; self.shortcut = shortcut
    }
    public static let separator = MacMenuItem("")
}

/// Which menu, by the place of each title or line on the way to it.
struct MenuPath: Codable, Equatable {
    var path: [Int]
    /// Only when choosing: whose menus these were and what the line said, so a menu that has changed is left alone.
    var app: String?
    var title: String?
}

struct MenuContents: Codable, Equatable {
    var path: [Int]
    var items: [MacMenuItem]
}

/// The menu messages, refused when larger or deeper than any real menu.
enum MenuWire {
    static let maxBytes = 256 * 1024, maxTitle = 200, maxTitles = 64, maxItems = 500, maxDepth = 8

    static func encode(_ value: some Encodable) -> Data? {
        let data = try? JSONEncoder().encode(value)
        return data.flatMap { $0.count <= maxBytes ? $0 : nil }
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        guard data.count <= maxBytes else { throw LinkError.tooLarge }
        guard let value = try? JSONDecoder().decode(type, from: data) else { throw LinkError.unexpected }
        return value
    }

    static func bar(_ data: Data) throws -> MacMenuBar {
        let bar = try decode(MacMenuBar.self, data)
        guard bar.titles.count <= maxTitles, (bar.titles + [bar.app]).allSatisfy({ $0.count <= maxTitle }) else { throw LinkError.tooLarge }
        return bar
    }

    static func path(_ data: Data) throws -> MenuPath {
        let found = try decode(MenuPath.self, data)
        guard valid(found.path) else { throw LinkError.unexpected }
        return found
    }

    static func contents(_ data: Data) throws -> MenuContents {
        let found = try decode(MenuContents.self, data)
        guard valid(found.path), found.items.count <= maxItems,
              found.items.allSatisfy({ $0.title.count <= maxTitle && $0.shortcut.count <= 16 }) else { throw LinkError.tooLarge }
        return found
    }

    private static func valid(_ path: [Int]) -> Bool { (1...maxDepth).contains(path.count) && path.allSatisfy { (0..<maxItems).contains($0) } }
}
