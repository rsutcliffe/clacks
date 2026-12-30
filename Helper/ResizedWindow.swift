import AppKit
import ApplicationServices
import FastLink

/// One window made the size of the viewer's, so that its picture arrives sharp, and how it was before.
/// Needs Accessibility, which typing and clicking already do.
@MainActor struct ResizedWindow {
    let window: CGWindowID
    private(set) var currentFrame: CGRect?
    private let element: AXUIElement
    private let before: CGRect

    /// Nil when the window cannot be found or is full screen. An app may still refuse the size, or take part of it.
    init?(app: pid_t, window: CGWindowID, frame: CGRect, viewer: (width: Int, height: Int)) {
        let root = AXUIElementCreateApplication(app)
        AXUIElementSetMessagingTimeout(root, 0.25)
        var list: CFTypeRef?
        let windows = AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &list) == .success ? (list as? [AXUIElement] ?? []) : []
        guard let (found, foundFrame) = Self.findWindow(in: windows, root: root, near: frame),
              Self.value(found, "AXFullScreen") as? Bool != true,
              let primary = NSScreen.screens.first else { return nil }
        // AppKit measures up from the foot of the first screen, windows are placed down from its top.
        let rooms = NSScreen.screens.map { screen in
            var room = screen.visibleFrame
            room.origin.y = primary.frame.maxY - room.maxY
            return room
        }
        let middle = CGPoint(x: foundFrame.midX, y: foundFrame.midY)
        guard let room = rooms.first(where: { $0.contains(middle) }) ?? rooms.first else { return nil }
        self.window = window
        element = found
        before = foundFrame
        let size = FittedWindow.size(viewer: viewer, room: room.size)
        let target = CGRect(x: min(max(foundFrame.minX, room.minX), room.maxX - size.width),
                            y: min(max(foundFrame.minY, room.minY), room.maxY - size.height), width: size.width, height: size.height)
        place(target)
        currentFrame = Self.frame(of: element) ?? target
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

    private static func findWindow(in windows: [AXUIElement], root: AXUIElement, near frame: CGRect) -> (AXUIElement, CGRect)? {
        if let exact = windows.first(where: { Self.frame(of: $0) == frame }) {
            return (exact, frame)
        }
        var best: (element: AXUIElement, frame: CGRect, delta: CGFloat)?
        for candidate in windows {
            guard let candidateFrame = Self.frame(of: candidate),
                  let delta = distance(from: candidateFrame, to: frame, tolerance: 4) else { continue }
            if best == nil || delta < best!.delta {
                best = (candidate, candidateFrame, delta)
            }
        }
        if let best { return (best.element, best.frame) }
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            guard let ref = value(root, attribute), CFGetTypeID(ref) == AXUIElementGetTypeID() else { continue }
            let candidate = ref as! AXUIElement
            guard value(candidate, "AXFullScreen") as? Bool != true,
                  let candidateFrame = Self.frame(of: candidate),
                  distance(from: candidateFrame, to: frame, tolerance: 24) != nil else { continue }
            return (candidate, candidateFrame)
        }
        return nil
    }

    private static func distance(from a: CGRect, to b: CGRect, tolerance: CGFloat) -> CGFloat? {
        let dx = abs(a.origin.x - b.origin.x)
        let dy = abs(a.origin.y - b.origin.y)
        let dw = abs(a.size.width - b.size.width)
        let dh = abs(a.size.height - b.size.height)
        guard dx <= tolerance, dy <= tolerance, dw <= tolerance, dh <= tolerance else { return nil }
        return dx + dy + dw + dh
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let at = value(element, kAXPositionAttribute), let size = value(element, kAXSizeAttribute) else { return nil }
        var frame = CGRect.zero
        guard AXValueGetValue(at as! AXValue, .cgPoint, &frame.origin), AXValueGetValue(size as! AXValue, .cgSize, &frame.size) else { return nil }
        return frame
    }
}
