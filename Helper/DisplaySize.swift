import CoreGraphics
import FastLink
import Foundation

/// Changes a display's size for as long as an iPad is visiting. macOS undoes it too, if the helper itself stops.
/// Kept by the whole helper, because one visit can begin while the last is still ending.
enum DisplaySize {
    private struct Change { var own: CGDisplayMode; var owner: ObjectIdentifier }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var changes: [CGDirectDisplayID: Change] = [:]
    nonisolated(unsafe) private static var known: [CGDirectDisplayID: [CGDisplayMode]] = [:]

    private static func size(_ m: CGDisplayMode) -> ScreenSize { ScreenSize(width: m.width, height: m.height, pixelWidth: m.pixelWidth) }

    static func sizes(_ display: CGDirectDisplayID) -> ScreenSizes? {
        lock.withLock {
            guard let now = CGDisplayCopyDisplayMode(display) else { return nil }
            let modes = known[display] ?? (CGDisplayCopyAllDisplayModes(display, [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary) as? [CGDisplayMode] ?? [])
                .filter { $0.isUsableForDesktopGUI() }
            known[display] = modes
            return ScreenSizes(own: size(changes[display]?.own ?? now), now: size(now), all: Array(Set(modes.map(size) + [size(now)])))
        }
    }

    static func use(_ wanted: ScreenSize, on display: CGDirectDisplayID, for owner: AnyObject) {
        lock.withLock {
            guard let now = CGDisplayCopyDisplayMode(display) else { return }
            let own = changes[display]?.own ?? now
            // The same refresh rate where there is one, then the nearest. macOS can refuse one rate and take another.
            let modes = wanted == size(own) ? [own] : (known[display] ?? []).filter { size($0) == wanted }.sorted { abs($0.refreshRate - own.refreshRate) < abs($1.refreshRate - own.refreshRate) }
            guard modes.contains(where: { CGDisplaySetDisplayMode(display, $0, nil) == .success }) else { return }
            changes[display] = Change(own: own, owner: ObjectIdentifier(owner))
        }
    }

    /// Does nothing when a newer visit has since chosen a size.
    static func restore(_ display: CGDirectDisplayID, for owner: AnyObject) {
        lock.withLock {
            guard let change = changes[display], change.owner == ObjectIdentifier(owner) else { return }
            changes[display] = nil
            known[display] = nil
            CGDisplaySetDisplayMode(display, change.own, nil)
        }
    }
}
