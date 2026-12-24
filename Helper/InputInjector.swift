import AppKit
import Carbon.HIToolbox
import FastLink

/// Turns the iPad's input into Mac events. Used on the server's queue only.
final class InputInjector: @unchecked Sendable {
    private let source = CGEventSource(stateID: .hidSystemState)
    private var buttons = Set<PointerButton>(), keys = Set<UInt16>()
    private var position = CGPoint.zero
    private var penNear = false
    private static let modifierKeys: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62]
    private static let arrows: Set<UInt16> = [MacKey.left, MacKey.right, MacKey.up, MacKey.down]
    private static let navigation: Set<UInt16> = Set(MacKey.functionKeys).union([MacKey.home, MacKey.end, MacKey.pageUp, MacKey.pageDown, MacKey.forwardDelete])

    func handle(_ event: InputEvent, on bounds: CGRect) {
        func point(_ p: ScreenPoint) -> CGPoint {
            CGPoint(x: min(bounds.minX + p.unit.x * bounds.width, bounds.maxX - 1), y: min(bounds.minY + p.unit.y * bounds.height, bounds.maxY - 1))
        }
        switch event {
        case .move(let p):
            let next = point(p), held = buttons.min { $0.rawValue < $1.rawValue }
            let type: CGEventType = switch held { case .left: .leftMouseDragged; case .right: .rightMouseDragged; case .middle: .otherMouseDragged; case nil: .mouseMoved }
            let event = mouse(type, next, held ?? .left)
            event?.setDoubleValueField(.mouseEventDeltaX, value: next.x - position.x)
            event?.setDoubleValueField(.mouseEventDeltaY, value: next.y - position.y)
            event?.post(tap: .cghidEventTap)
            position = next
        case .button(let button, let down, let clicks, let p):
            position = point(p)
            if down { buttons.insert(button) } else { guard buttons.remove(button) != nil else { return } }
            press(button, down, clicks)
        case .scroll(let dx, let dy, let p):
            if position != point(p) { position = point(p); mouse(.mouseMoved, position, .left)?.post(tap: .cghidEventTap) }
            let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)
            event?.flags = held
            event?.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event?.post(tap: .cghidEventTap)
        case .key(let code, let down, let modifiers, let isRepeat):
            if down { keys.insert(code) } else { keys.remove(code) }
            key(code, down, modifiers, isRepeat)
        case .text(let text, let modifiers):
            if modifiers.isDisjoint(with: [.command, .control, .option]) { type(text) } else { shortcut(text, modifiers) }
        case .nudge(let dx, let dy):
            // From wherever the pointer is now: a game may have moved it back to the middle.
            let from = CGEvent(source: nil)?.location ?? position
            position = CGPoint(x: min(max(from.x + Double(dx), bounds.minX), bounds.maxX - 1), y: min(max(from.y + Double(dy), bounds.minY), bounds.maxY - 1))
            let held = buttons.min { $0.rawValue < $1.rawValue }
            let type: CGEventType = switch held { case .left: .leftMouseDragged; case .right: .rightMouseDragged; case .middle: .otherMouseDragged; case nil: .mouseMoved }
            let event = mouse(type, position, held ?? .left)
            event?.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx))        // the movement itself, even at an edge
            event?.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy))
            event?.post(tap: .cghidEventTap)
        case .press(let button, let down):
            position = CGEvent(source: nil)?.location ?? position
            if down { buttons.insert(button) } else { guard buttons.remove(button) != nil else { return } }
            press(button, down, 1)
        case .pen(let phase, let p, let pressure, let x, let y, let clicks):
            position = point(p)
            pen(phase, Double(pressure) / 65535, CGVector(dx: Double(x) / 1000, dy: Double(y) / 1000), clicks)
        }
    }

    /// An iPad that vanishes in the middle of a drag must not leave the button down.
    func releaseAll() {
        for button in buttons { press(button, false, 1) }
        for code in keys { key(code, false, [], false) }
        if penNear { proximity(false) }
        buttons = []
        keys = []
    }

    /// A pencil is a tablet's pen to the Mac: drawing programs read how hard it presses and how it leans.
    private func pen(_ phase: PenPhase, _ pressure: Double, _ tilt: CGVector, _ clicks: UInt8) {
        guard phase != .away else { if penNear { proximity(false) }; return }
        if !penNear { proximity(true) }
        let type: CGEventType
        switch phase {
        case .down: buttons.insert(.left); type = .leftMouseDown
        case .up: guard buttons.remove(.left) != nil else { return }; type = .leftMouseUp
        default: type = buttons.contains(.left) ? .leftMouseDragged : .mouseMoved
        }
        guard let event = mouse(type, position, .left) else { return }
        event.setIntegerValueField(.mouseEventSubtype, value: 1)                    // a tablet point
        event.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        event.setDoubleValueField(.mouseEventPressure, value: pressure)
        event.setIntegerValueField(.tabletEventDeviceID, value: 1)
        event.setIntegerValueField(.tabletEventPointX, value: Int64(position.x))
        event.setIntegerValueField(.tabletEventPointY, value: Int64(position.y))
        event.setDoubleValueField(.tabletEventPointPressure, value: pressure)
        event.setDoubleValueField(.tabletEventTiltX, value: tilt.dx)
        event.setDoubleValueField(.tabletEventTiltY, value: tilt.dy)
        event.post(tap: .cghidEventTap)
    }

    private func proximity(_ near: Bool) {
        penNear = near
        guard let event = CGEvent(source: source) else { return }
        event.type = .tabletProximity
        event.setIntegerValueField(.tabletProximityEventDeviceID, value: 1)
        event.setIntegerValueField(.tabletProximityEventPointerType, value: 1)      // the writing end
        event.setIntegerValueField(.tabletProximityEventEnterProximity, value: near ? 1 : 0)
        event.post(tap: .cghidEventTap)
    }

    private func mouse(_ type: CGEventType, _ p: CGPoint, _ button: PointerButton) -> CGEvent? {
        let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: button == .left ? .left : button == .right ? .right : .center)
        event?.flags = held
        return event
    }

    /// The modifiers whose keys the iPad is holding. Without this a click takes whatever the system last saw, and a
    /// Control left behind by a shortcut turns every click into a right click.
    private var held: CGEventFlags {
        var f: CGEventFlags = []
        for code in keys {
            switch code {
            case 54, 55: f.insert(.maskCommand)
            case 56, 60: f.insert(.maskShift)
            case 58, 61: f.insert(.maskAlternate)
            case 59, 62: f.insert(.maskControl)
            default: break
            }
        }
        return f
    }

    private func press(_ button: PointerButton, _ down: Bool, _ clicks: UInt8) {
        let type: CGEventType = switch button {
        case .left: down ? .leftMouseDown : .leftMouseUp
        case .right: down ? .rightMouseDown : .rightMouseUp
        case .middle: down ? .otherMouseDown : .otherMouseUp
        }
        let event = mouse(type, position, button)
        event?.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        event?.post(tap: .cghidEventTap)
    }

    private func flags(_ m: KeyModifiers) -> CGEventFlags {
        var f: CGEventFlags = []
        if m.contains(.shift) { f.insert(.maskShift) }
        if m.contains(.control) { f.insert(.maskControl) }
        if m.contains(.option) { f.insert(.maskAlternate) }
        if m.contains(.command) { f.insert(.maskCommand) }
        if m.contains(.capsLock) { f.insert(.maskAlphaShift) }
        return f
    }

    private func key(_ code: UInt16, _ down: Bool, _ modifiers: KeyModifiers, _ isRepeat: Bool) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        if Self.modifierKeys.contains(code) { event.type = .flagsChanged }
        var f = flags(modifiers)
        // Real arrow keys carry these, and shortcuts such as Control-Left for switching spaces check for them.
        if Self.arrows.contains(code) { f.formUnion([.maskSecondaryFn, .maskNumericPad]) }
        if Self.navigation.contains(code) { f.insert(.maskSecondaryFn) }
        event.flags = f
        event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
        event.post(tap: .cghidEventTap)
        // A shortcut's modifiers came with the key, with no key of their own to let go, so the Mac goes on holding them.
        if !down, !Self.modifierKeys.contains(code), f != held, let release = CGEvent(keyboardEventSource: source, virtualKey: 59, keyDown: false) {
            release.type = .flagsChanged
            release.flags = held
            release.post(tap: .cghidEventTap)
        }
    }

    private func type(_ text: String) {
        for character in text {
            if character.isNewline { tap(MacKey.returnKey, []); continue }
            if character == "\t" { tap(MacKey.tab, []); continue }
            let units = Array(String(character).utf16)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                event?.flags = []
                event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                event?.post(tap: .cghidEventTap)
            }
        }
    }

    private func tap(_ code: UInt16, _ modifiers: KeyModifiers) { key(code, true, modifiers, false); key(code, false, modifiers, false) }

    /// Command-Z must be the key that types Z on this Mac's own layout, which is not in the same place on every keyboard.
    private func shortcut(_ text: String, _ modifiers: KeyModifiers) {
        let layout = DispatchQueue.main.sync { Self.currentLayout() }
        for character in text.lowercased() {
            if let code = layout[character] { tap(code, modifiers) }
        }
    }

    private static func currentLayout() -> [Character: UInt16] {
        guard let input = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(input, kTISPropertyUnicodeKeyLayoutData) else { return [:] }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        return data.withUnsafeBytes { raw in
            let layout = raw.baseAddress!.assumingMemoryBound(to: UCKeyboardLayout.self)
            var table: [Character: UInt16] = [:]
            for code in UInt16(0)..<51 {
                var dead: UInt32 = 0, length = 0
                var characters = [UniChar](repeating: 0, count: 4)
                guard UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                     &dead, characters.count, &length, &characters) == noErr, length == 1 else { continue }
                table[Character(String(decoding: characters.prefix(1), as: UTF16.self)), default: code] = code
            }
            return table
        }
    }
}
