import CoreGraphics

/// The virtual screen and the curtain, kept by the whole helper because one visit can begin while the last is ending.
@MainActor enum Stage {
    private static var screen: VirtualDisplay?      // one for as long as the helper runs
    private static var inUse = false
    private static var owner: ObjectIdentifier?
    /// Every visit that asked for the screens to be covered. They stay covered until the last has gone.
    private static var hiding: Set<ObjectIdentifier> = []

    /// The new screen's number, or nil when macOS would not make one.
    static func fit(_ sizes: [(width: Int, height: Int)], for visit: AnyObject) async -> CGDirectDisplayID? {
        await use(sizes, rate: 60, for: visit) { $0.takeOver(preferred: $1) }
    }

    /// The same screen, beside the Mac's own rather than in place of them.
    static func extend(_ sizes: [(width: Int, height: Int)], rate: Int, for visit: AnyObject) async -> CGDirectDisplayID? {
        await use(sizes, rate: rate, for: visit) { $0.extend(preferred: $1) }
    }

    /// The virtual screen's number, once there has been one.
    static var id: CGDirectDisplayID? { screen?.id }

    /// Puts the virtual screen away again, during a visit.
    static func rest(for visit: AnyObject) {
        guard owner == ObjectIdentifier(visit), inUse else { return }
        screen?.park()
        inUse = false
    }

    private static func use(_ sizes: [(width: Int, height: Int)], rate: Int, for visit: AnyObject,
                            place: (VirtualDisplay, (width: Int, height: Int)) -> Bool) async -> CGDirectDisplayID? {
        owner = ObjectIdentifier(visit)
        if screen == nil { screen = VirtualDisplay() }
        guard let screen, let first = sizes.first, screen.shape(sizes, rate: rate) else { return nil }
        for _ in 0..<40 {                                           // macOS takes a moment to notice
            if place(screen, first) { inUse = true; return screen.id }
            try? await Task.sleep(for: .milliseconds(100))
            guard owner == ObjectIdentifier(visit) else { return nil }
        }
        screen.park()
        return nil
    }

    static func hide(for visit: AnyObject) {
        hiding.insert(ObjectIdentifier(visit))
        Curtain.close(VirtualDisplay.online().filter { $0 != screen?.id })
    }

    /// Does nothing when a newer visit has taken over.
    static func end(for visit: ObjectIdentifier) {
        if hiding.remove(visit) != nil, hiding.isEmpty { Curtain.open() }
        guard owner == visit else { return }
        owner = nil
        if inUse { screen?.park(); inUse = false }
    }

}
