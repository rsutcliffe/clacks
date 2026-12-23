import AppKit
import Carbon.HIToolbox
import FastLink

/// Turns the iPad's input into Mac events. Used on the server's queue only.
final class InputInjector: @unchecked Sendable {
    private let source = CGEventSource(stateID: .hidSystemState)
    private var buttons = Set<PointerButton>(), keys = Set<UInt16>()
    private var position = CGPoint.zero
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
            event?.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event?.post(tap: .cghidEventTap)
        case .key(let code, let down, let modifiers, let isRepeat):
            if down { keys.insert(code) } else { keys.remove(code) }
            key(code, down, modifiers, isRepeat)
        case .text(let text, let modifiers):
            if modifiers.isDisjoint(with: [.command, .control, .option]) { type(text) } else { shortcut(text, modifiers) }
        }
    }

    /// An iPad that vanishes in the middle of a drag must not leave the button down.
    func releaseAll() {
        for button in buttons { press(button, false, 1) }
        for code in keys { key(code, false, [], false) }
        buttons = []
        keys = []
    }

    private func mouse(_ type: CGEventType, _ p: CGPoint, _ button: PointerButton) -> CGEvent? {
        CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: button == .left ? .left : button == .right ? .right : .center)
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
