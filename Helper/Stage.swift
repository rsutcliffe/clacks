import CoreGraphics

/// The virtual screen and the curtain, kept by the whole helper because one visit can begin while the last is ending.
@MainActor enum Stage {
    private static var screen: VirtualDisplay?      // one for as long as the helper runs
    private static var inUse = false
    private static var owner: ObjectIdentifier?

    /// The new screen's number, or nil when macOS would not make one.
    static func fit(_ sizes: [(width: Int, height: Int)], for visit: AnyObject) async -> CGDirectDisplayID? {
        owner = ObjectIdentifier(visit)
        if screen == nil { screen = VirtualDisplay() }
        guard let screen, let first = sizes.first, screen.shape(sizes) else { return nil }
        for _ in 0..<40 {                                           // macOS takes a moment to notice
            if screen.takeOver(preferred: first) { inUse = true; return screen.id }
            try? await Task.sleep(for: .milliseconds(100))
            guard owner == ObjectIdentifier(visit) else { return nil }
        }
        screen.park()
        return nil
    }

    static func hide(for visit: AnyObject) {
        owner = ObjectIdentifier(visit)
        Curtain.close(VirtualDisplay.online().filter { $0 != screen?.id })
    }

    /// Does nothing when a newer visit has taken over.
    static func end(for visit: ObjectIdentifier) {
        guard owner == visit else { return }
        owner = nil
        Curtain.open()
        if inUse { screen?.park(); inUse = false }
    }

}
