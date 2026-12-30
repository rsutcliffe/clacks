import CoreGraphics

/// Virtual screens and the curtain, kept by the whole helper because one visit can begin while the last is ending.
@MainActor enum Stage {
    private static let maxDisplays = 3
    private struct Slot {
        let display: VirtualDisplay
        var owner: ObjectIdentifier?
        var inUse = false
        var isFit = false
        var token: UInt64 = 0
    }
    private static var pool: [Slot] = []
    private static var fitOwner: ObjectIdentifier?
    /// Every visit that asked for the screens to be covered. They stay covered until the last has gone.
    private static var hiding: Set<ObjectIdentifier> = []

    /// All virtual display numbers managed by the helper (active and parked).
    static var ids: Set<CGDirectDisplayID> { Set(pool.map(\.display.id)) }

    /// The primary virtual screen's number, once there has been one.
    static var id: CGDirectDisplayID? { pool.first(where: { $0.isFit })?.display.id ?? pool.first?.display.id }

    /// Whether `visit` can use an extended virtual display (already owns one, or a free/new slot is available).
    static func canExtend(for visit: AnyObject) -> Bool {
        let visitID = ObjectIdentifier(visit)
        return pool.contains(where: { ($0.owner == visitID && !$0.isFit) || ($0.owner == nil && !$0.inUse) }) || pool.count < maxDisplays
    }

    /// The new screen's number, or nil when macOS would not make one.
    static func fit(_ sizes: [(width: Int, height: Int)], for visit: AnyObject) async -> CGDirectDisplayID? {
        let visitID = ObjectIdentifier(visit)
        fitOwner = visitID
        guard let index = acquireSlot(for: visitID, isFit: true) else { return nil }
        return await place(slotIndex: index, sizes: sizes, rate: 60, for: visitID, isFit: true) { display, first in
            display.takeOver(preferred: first)
        }
    }

    /// An independent virtual screen placed beside active displays, one per visit up to `maxDisplays`.
    static func extend(_ sizes: [(width: Int, height: Int)], rate: Int, for visit: AnyObject) async -> CGDirectDisplayID? {
        let visitID = ObjectIdentifier(visit)
        guard let index = acquireSlot(for: visitID, isFit: false) else { return nil }
        return await place(slotIndex: index, sizes: sizes, rate: rate, for: visitID, isFit: false) { display, first in
            let excluded = Set(pool.enumerated().compactMap { i, slot in (i == index || !slot.inUse) ? slot.display.id : nil })
            let originX = VirtualDisplay.rightmostX(excluding: excluded)
            return display.extend(preferred: first, beside: originX)
        }
    }

    /// Puts this visit's virtual screen away again, during a visit.
    static func rest(for visit: AnyObject) {
        release(ObjectIdentifier(visit))
    }

    private static func acquireSlot(for visitID: ObjectIdentifier, isFit: Bool) -> Int? {
        if isFit, let existingFit = pool.firstIndex(where: { $0.isFit }) {
            return existingFit
        }
        if let owned = pool.firstIndex(where: { $0.owner == visitID }) {
            return owned
        }
        if let free = pool.firstIndex(where: { $0.owner == nil && !$0.inUse }) {
            return free
        }
        guard pool.count < maxDisplays, let created = VirtualDisplay(serial: UInt32(pool.count + 1)) else { return nil }
        pool.append(Slot(display: created))
        return pool.count - 1
    }

    private static func place(slotIndex index: Int, sizes: [(width: Int, height: Int)], rate: Int,
                              for visitID: ObjectIdentifier, isFit: Bool,
                              apply: (VirtualDisplay, (width: Int, height: Int)) -> Bool) async -> CGDirectDisplayID? {
        pool[index].owner = visitID
        pool[index].isFit = isFit
        pool[index].token &+= 1
        let token = pool[index].token
        guard let first = sizes.first, pool[index].display.shape(sizes, rate: rate) else {
            if pool[index].owner == visitID && pool[index].token == token { release(visitID) }
            return nil
        }
        for _ in 0..<40 {                                           // macOS takes a moment to notice
            if apply(pool[index].display, first) {
                pool[index].inUse = true
                return pool[index].display.id
            }
            try? await Task.sleep(for: .milliseconds(100))
            guard pool[index].owner == visitID, pool[index].token == token, (!isFit || fitOwner == visitID) else { return nil }
        }
        if pool[index].owner == visitID && pool[index].token == token { release(visitID) }
        return nil
    }

    static func hide(for visit: AnyObject) {
        hiding.insert(ObjectIdentifier(visit))
        Curtain.close(VirtualDisplay.online().filter { !ids.contains($0) })
    }

    /// Parks only this visit's virtual screen, and opens the curtain when the last hiding visit ends.
    static func end(for visit: ObjectIdentifier) {
        if hiding.remove(visit) != nil, hiding.isEmpty { Curtain.open() }
        release(visit)
    }

    private static func release(_ visitID: ObjectIdentifier) {
        if fitOwner == visitID { fitOwner = nil }
        guard let index = pool.firstIndex(where: { $0.owner == visitID }) else { return }
        pool[index].display.park(avoiding: ids)
        pool[index].owner = nil
        pool[index].inUse = false
        pool[index].isFit = false
        pool[index].token &+= 1
    }

}
