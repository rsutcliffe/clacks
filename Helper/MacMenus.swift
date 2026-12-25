import AppKit
import ApplicationServices
import FastLink

/// Reads and presses another app's menus through Accessibility, which the helper already has for typing.
/// Every call can take as long as that app takes to answer, so none is made on a thread that draws or captures.
enum MacMenus {
    static func bar(of app: NSRunningApplication) -> MacMenuBar? {
        let titles = tops(app).map { title($0) }
        guard let name = app.localizedName, !titles.isEmpty else { return nil }
        return MacMenuBar(app: String(name.prefix(200)), titles: titles.prefix(64).map { String($0.prefix(200)) })
    }

    static func items(of app: NSRunningApplication, at path: [Int]) -> [MacMenuItem] {
        guard let menu = menu(of: app, at: path) else { return [] }
        return children(menu).prefix(500).map { item in
            let name = String(title(item).prefix(200))
            guard !name.isEmpty else { return .separator }
            return MacMenuItem(name, enabled: value(item, kAXEnabledAttribute) as? Bool ?? true,
                               marked: (value(item, kAXMenuItemMarkCharAttribute) as? String)?.isEmpty == false,
                               hasSubmenu: !children(item).isEmpty, shortcut: shortcut(item))
        }
    }

    static func press(in app: NSRunningApplication, at path: [Int], saying wanted: String) {
        guard let last = path.last, let menu = menu(of: app, at: Array(path.dropLast())) else { return }
        let lines = children(menu)
        guard lines.indices.contains(last), String(title(lines[last]).prefix(200)) == wanted else { return }
        AXUIElementPerformAction(lines[last], kAXPressAction as CFString)
    }

    /// The menus along the top, without the Apple menu, which is the Mac's own and not the app's.
    private static func tops(_ app: NSRunningApplication) -> [AXUIElement] {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 1)
        guard let bar = value(root, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return [] }
        return Array(children(bar as! AXUIElement).dropFirst())
    }

    /// The open list under the title or line at `path`.
    private static func menu(of app: NSRunningApplication, at path: [Int]) -> AXUIElement? {
        var found = tops(app)
        var menu: AXUIElement?
        for index in path {
            if let menu { found = children(menu) }
            guard found.indices.contains(index), let next = children(found[index]).first else { return nil }
            menu = next
        }
        return menu
    }

    private static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var out: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &out) == .success ? out : nil
    }
    private static func children(_ element: AXUIElement) -> [AXUIElement] { value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
    private static func title(_ element: AXUIElement) -> String { value(element, kAXTitleAttribute) as? String ?? "" }

    private static func shortcut(_ item: AXUIElement) -> String {
        // A key with no printable character, such as Delete, is left unsaid, as its symbols alone would mislead.
        guard let key = value(item, kAXMenuItemCmdCharAttribute) as? String, !key.isEmpty, key.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value != 127 }) else { return "" }
        let held = value(item, kAXMenuItemCmdModifiersAttribute) as? Int ?? 0      // shift 1, option 2, control 4, no command 8
        return (held & 4 != 0 ? "⌃" : "") + (held & 2 != 0 ? "⌥" : "") + (held & 1 != 0 ? "⇧" : "") + (held & 8 == 0 ? "⌘" : "") + key.prefix(8)
    }
}
