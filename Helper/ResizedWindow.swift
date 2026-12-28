import AppKit
import ApplicationServices
import FastLink

/// One window made the size of the viewer's, so that its picture arrives sharp, and how it was before.
/// Needs Accessibility, which typing and clicking already do.
@MainActor struct ResizedWindow {
    let window: CGWindowID
    private let element: AXUIElement
    private let before: CGRect

    /// Nil when the window cannot be found or is full screen. An app may still refuse the size, or take part of it.
    init?(app: pid_t, window: CGWindowID, frame: CGRect, viewer: (width: Int, height: Int)) {
        let root = AXUIElementCreateApplication(app)
        AXUIElementSetMessagingTimeout(root, 0.25)
        var list: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &list) == .success,
              let found = (list as? [AXUIElement])?.first(where: { Self.frame(of: $0) == frame }),
              Self.value(found, "AXFullScreen") as? Bool != true,
              let primary = NSScreen.screens.first else { return nil }
        // AppKit measures up from the foot of the first screen, windows are placed down from its top.
        let rooms = NSScreen.screens.map { screen in
            var room = screen.visibleFrame
            room.origin.y = primary.frame.maxY - room.maxY
            return room
        }
        let middle = CGPoint(x: frame.midX, y: frame.midY)
        guard let room = rooms.first(where: { $0.contains(middle) }) ?? rooms.first else { return nil }
        self.window = window
        element = found
        before = frame
        let size = FittedWindow.size(viewer: viewer, room: room.size)
        place(CGRect(x: min(max(frame.minX, room.minX), room.maxX - size.width),
                     y: min(max(frame.minY, room.minY), room.maxY - size.height), width: size.width, height: size.height))
    }

    func restore() { place(before) }

    private func place(_ to: CGRect) {
        var origin = to.origin, size = to.size
        guard let at = AXValueCreate(.cgPoint, &origin), let large = AXValueCreate(.cgSize, &size) else { return }
        // Moved first so there is room to grow, and again in case the new size pushed it.
        AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, at)
        AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, large)
        AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, at)
    }

    private static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var out: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &out) == .success ? out : nil
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let at = value(element, kAXPositionAttribute), let size = value(element, kAXSizeAttribute) else { return nil }
        var frame = CGRect.zero
        guard AXValueGetValue(at as! AXValue, .cgPoint, &frame.origin), AXValueGetValue(size as! AXValue, .cgSize, &frame.size) else { return nil }
        return frame
    }
}
