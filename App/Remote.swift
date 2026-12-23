import CoreGraphics
import FastLink
import Foundation
import RFB

/// Input for the Mac, whichever way it is connected. Points are 0...1 across and down its screen.
@MainActor protocol Remote: AnyObject {
    func move(to p: CGPoint)
    func button(_ button: PointerButton, down: Bool, clicks: Int, at p: CGPoint)
    /// Points of finger travel, positive down and right.
    func scroll(dx: CGFloat, dy: CGFloat, at p: CGPoint)
    func key(_ key: KeyPress, down: Bool, isRepeat: Bool)
    func type(_ text: String, modifiers: KeyModifiers)
    func releaseAll()
    /// Whether the other end takes a pencil and mouse movements.
    var takesPrecise: Bool { get }
    func nudge(dx: CGFloat, dy: CGFloat)
    func press(_ button: PointerButton, down: Bool)
    func pen(_ phase: PenPhase, at p: CGPoint, pressure: CGFloat, tilt: CGVector, clicks: Int)
}

extension Remote {
    var takesPrecise: Bool { false }
    func nudge(dx: CGFloat, dy: CGFloat) {}
    func press(_ button: PointerButton, down: Bool) {}
    func pen(_ phase: PenPhase, at p: CGPoint, pressure: CGFloat, tilt: CGVector, clicks: Int) {}
}

/// One physical key: its place on the keyboard (USB HID usage) and what it types here.
struct KeyPress: Equatable {
    var hid: Int
    var characters = ""
    var plain = ""
    var modifiers: KeyModifiers = []

    static let v = 0x19, c = 0x06, x = 0x1B
    static let modifierKeys: [Int: KeyModifiers] = [0xE0: .control, 0xE1: .shift, 0xE2: .option, 0xE3: .command,
                                                    0xE4: .control, 0xE5: .shift, 0xE6: .option, 0xE7: .command]
}

/// Through the Mac helper: keys travel by their place on the keyboard.
@MainActor final class FastRemote: Remote {
    private let send: (InputEvent) -> Void
    private var held: [Int: UInt16] = [:]
    private var buttons = Set<PointerButton>(), last = ScreenPoint(x: 0, y: 0)
    private var owedX: CGFloat = 0, owedY: CGFloat = 0
    var takesPrecise = false
    private var movedX: CGFloat = 0, movedY: CGFloat = 0
    private var pressedInPlace = Set<PointerButton>()

    func nudge(dx: CGFloat, dy: CGFloat) {
        movedX += dx; movedY += dy
        let x = movedX.rounded(.towardZero), y = movedY.rounded(.towardZero)
        guard x != 0 || y != 0 else { return }
        movedX -= x; movedY -= y
        send(.nudge(dx: Int32(x), dy: Int32(y)))
    }

    func press(_ button: PointerButton, down: Bool) {
        if down { pressedInPlace.insert(button) } else { pressedInPlace.remove(button) }
        send(.press(button, down: down))
    }

    func pen(_ phase: PenPhase, at p: CGPoint, pressure: CGFloat, tilt: CGVector, clicks: Int) {
        last = ScreenPoint(p)
        func thousandths(_ v: CGFloat) -> Int32 { Int32((min(max(v, -1), 1) * 1000).rounded()) }
        send(.pen(phase, at: last, pressure: UInt16((min(max(pressure, 0), 1) * 65535).rounded()), tiltX: thousandths(tilt.dx), tiltY: thousandths(tilt.dy), clicks: UInt8(clamping: min(max(clicks, 1), 3))))
    }

    init(send: @escaping (InputEvent) -> Void) { self.send = send }

    func move(to p: CGPoint) { last = ScreenPoint(p); send(.move(last)) }

    func button(_ button: PointerButton, down: Bool, clicks: Int, at p: CGPoint) {
        last = ScreenPoint(p)
        if down { buttons.insert(button) } else { buttons.remove(button) }
        send(.button(button, down: down, clicks: UInt8(clamping: min(clicks, 3)), at: last))
    }

    func scroll(dx: CGFloat, dy: CGFloat, at p: CGPoint) {
        owedX += dx; owedY += dy                          // whole points only, so keep the remainder
        let x = owedX.rounded(.towardZero), y = owedY.rounded(.towardZero)
        guard x != 0 || y != 0 else { return }
        owedX -= x; owedY -= y
        send(.scroll(dx: Int32(x), dy: Int32(y), at: ScreenPoint(p)))
    }

    func key(_ key: KeyPress, down: Bool, isRepeat: Bool) {
        guard let code = MacKey.code(hid: key.hid) else { return }
        held[key.hid] = down ? code : nil
        send(.key(code: code, down: down, modifiers: key.modifiers, isRepeat: isRepeat))
    }

    func type(_ text: String, modifiers: KeyModifiers) {
        for piece in text.pieces(ofUTF8: 2000) { send(.text(piece, modifiers: modifiers)) }
    }

    func releaseAll() {
        for button in buttons { send(.button(button, down: false, clicks: 1, at: last)) }
        for code in held.values { send(.key(code: code, down: false, modifiers: [], isRepeat: false)) }
        for button in pressedInPlace { send(.press(button, down: false)) }
        pressedInPlace = []
        buttons = []; held = [:]
    }
}

/// Through Screen Sharing: keys travel by the character they type.
@MainActor final class ScreenSharingRemote: Remote {
    /// Mac points for one notch of the wheel. VNC has no finer scrolling.
    private static let notch: CGFloat = 9

    private let size: () -> CGSize
    private let pointer: (Int, Int, PointerButtons) -> Void
    private let key: (UInt32, Bool) -> Void
    private var buttons = PointerButtons(), at = CGPoint.zero
    private var down: [Int: UInt32] = [:]
    private var added: [Int: KeyModifiers] = [:]
    private var owedX: CGFloat = 0, owedY: CGFloat = 0

    init(size: @escaping () -> CGSize, pointer: @escaping (Int, Int, PointerButtons) -> Void, key: @escaping (UInt32, Bool) -> Void) {
        self.size = size; self.pointer = pointer; self.key = key
    }

    private func send(_ extra: PointerButtons = []) {
        let s = size()
        pointer(min(Int(at.x * s.width), max(Int(s.width) - 1, 0)), min(Int(at.y * s.height), max(Int(s.height) - 1, 0)), buttons.union(extra))
    }

    func move(to p: CGPoint) { at = p; send() }

    func button(_ button: PointerButton, down: Bool, clicks: Int, at p: CGPoint) {
        at = p
        send()                                             // be there first, then press
        let bit: PointerButtons = switch button { case .left: .left; case .right: .right; case .middle: .middle }
        if down { buttons.insert(bit) } else { buttons.remove(bit) }
        send()
    }

    func scroll(dx: CGFloat, dy: CGFloat, at p: CGPoint) {
        at = p
        owedX += dx; owedY += dy
        func turn(_ owed: inout CGFloat, _ positive: PointerButtons, _ negative: PointerButtons) {
            while abs(owed) >= Self.notch {
                send(owed > 0 ? positive : negative)
                send()
                owed -= owed > 0 ? Self.notch : -Self.notch
            }
        }
        turn(&owedY, .scrollUp, .scrollDown)
        turn(&owedX, .scrollLeft, .scrollRight)
    }

    private static let modifierSyms: [(KeyModifiers, UInt32)] = [(.shift, Keysym.shift), (.control, Keysym.control), (.option, Keysym.option), (.command, Keysym.command)]

    /// Keys that type nothing.
    private static let special: [Int: UInt32] = {
        var t: [Int: UInt32] = [0x28: Keysym.returnKey, 0x29: Keysym.escape, 0x2A: Keysym.backspace, 0x2B: Keysym.tab, 0x4A: Keysym.home, 0x4B: Keysym.pageUp,
                                0x4C: Keysym.forwardDelete, 0x4D: Keysym.end, 0x4E: Keysym.pageDown, 0x4F: Keysym.right, 0x50: Keysym.left, 0x51: Keysym.down,
                                0x52: Keysym.up, 0x58: Keysym.returnKey]
        for i in 0..<12 { t[0x3A + i] = Keysym.function(i + 1) }
        for (hid, modifier) in KeyPress.modifierKeys { t[hid] = modifierSyms.first { $0.0 == modifier }!.1 }
        return t
    }()

    static func keysym(_ press: KeyPress) -> UInt32? {
        if let special = special[press.hid] { return special }
        // With Command, Control or Option held the Mac works out the result itself, so it gets the plain key.
        let text = press.modifiers.isDisjoint(with: [.command, .control, .option]) || press.plain.isEmpty ? press.characters : press.plain
        guard let scalar = text.precomposedStringWithCanonicalMapping.unicodeScalars.first, scalar.value >= 0x20 else { return nil }
        return Keysym.character(scalar)
    }

    func key(_ press: KeyPress, down isDown: Bool, isRepeat: Bool) {
        if isDown {
            guard let sym = isRepeat ? down[press.hid] : Self.keysym(press) else { return }
            if !isRepeat, KeyPress.modifierKeys[press.hid] == nil {
                let physical = down.keys.reduce(into: KeyModifiers()) { if let m = KeyPress.modifierKeys[$1] { $0.insert(m) } }
                let missing = press.modifiers.subtracting(physical)
                added[press.hid] = missing
                hold(missing, true)
            }
            down[press.hid] = sym
            key(sym, true)
        } else if let sym = down.removeValue(forKey: press.hid) {
            key(sym, false)                                 // the same key that went down, whatever it would type now
            hold(added.removeValue(forKey: press.hid) ?? [], false)
        }
    }

    private func hold(_ modifiers: KeyModifiers, _ isDown: Bool) {
        for (modifier, sym) in Self.modifierSyms where modifiers.contains(modifier) { key(sym, isDown) }
    }

    func type(_ text: String, modifiers: KeyModifiers) {
        hold(modifiers, true)
        let text = modifiers.isEmpty ? text : text.lowercased()
        for scalar in text.replacingOccurrences(of: "\r\n", with: "\n").precomposedStringWithCanonicalMapping.unicodeScalars {
            // Capitals need Shift as well: the Mac turns each character back into a key.
            let shifted = modifiers.isEmpty && scalar.properties.isUppercase
            if shifted { key(Keysym.shift, true) }
            key(Keysym.character(scalar), true)
            key(Keysym.character(scalar), false)
            if shifted { key(Keysym.shift, false) }
        }
        hold(modifiers, false)
    }

    func releaseAll() {
        for sym in down.values { key(sym, false) }
        for modifiers in added.values { hold(modifiers, false) }
        down = [:]; added = [:]
        if !buttons.isEmpty { buttons = []; send() }
    }
}

extension String {
    /// Splits between characters so that no piece is longer than `limit` bytes.
    func pieces(ofUTF8 limit: Int) -> [String] {
        var out: [String] = [], piece = "", count = 0
        for character in self {
            let size = character.utf8.count
            if count + size > limit, !piece.isEmpty { out.append(piece); piece = ""; count = 0 }
            piece.append(character)
            count += size
        }
        return piece.isEmpty ? out : out + [piece]
    }
}
