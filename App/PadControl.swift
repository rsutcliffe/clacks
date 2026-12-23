import FastLink
import GameController
import UIKit

/// A game controller played as the Mac's keyboard and mouse, in the usual layout for games.
/// macOS only takes a real controller from another program with a permission that Apple has to grant.
@MainActor final class PadControl: NSObject {
    enum Button: CaseIterable { case a, b, x, y, leftShoulder, rightShoulder, leftTrigger, rightTrigger, up, down, left, right, menu, options, leftStick, rightStick }

    struct State: Equatable {
        var move = CGVector.zero, look = CGVector.zero          // -1...1, right and up
        var buttons = Set<Button>()
    }

    private enum Output: Hashable { case key(Int, String), mouse(PointerButton) }

    static let summary = "Left stick W A S D, right stick mouse, triggers click, A Space, B C, X R, Y E, Menu Escape."

    private static let keys: [Button: Output] = [
        .a: .key(0x2C, " "), .b: .key(0x06, "c"), .x: .key(0x15, "r"), .y: .key(0x08, "e"),
        .leftShoulder: .key(0x14, "q"), .rightShoulder: .key(0x09, "f"),
        .leftTrigger: .mouse(.right), .rightTrigger: .mouse(.left),
        .up: .key(0x52, ""), .down: .key(0x51, ""), .left: .key(0x50, ""), .right: .key(0x4F, ""),
        .menu: .key(0x29, ""), .options: .key(0x2B, ""),
        .leftStick: .key(0xE1, ""), .rightStick: .key(0x19, "v"),
    ]

    private weak var screen: ScreenView?
    private var link: CADisplayLink?
    private var held = Set<Output>()

    init(screen: ScreenView) { self.screen = screen }

    func start() {
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
        apply(State(), over: 0)
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let pad = GCController.current?.extendedGamepad else { return apply(State(), over: 0) }
        var state = State(move: CGVector(dx: CGFloat(pad.leftThumbstick.xAxis.value), dy: CGFloat(pad.leftThumbstick.yAxis.value)),
                          look: CGVector(dx: CGFloat(pad.rightThumbstick.xAxis.value), dy: CGFloat(pad.rightThumbstick.yAxis.value)))
        let inputs: [(Button, GCControllerButtonInput?)] = [
            (.a, pad.buttonA), (.b, pad.buttonB), (.x, pad.buttonX), (.y, pad.buttonY),
            (.leftShoulder, pad.leftShoulder), (.rightShoulder, pad.rightShoulder), (.leftTrigger, pad.leftTrigger), (.rightTrigger, pad.rightTrigger),
            (.up, pad.dpad.up), (.down, pad.dpad.down), (.left, pad.dpad.left), (.right, pad.dpad.right),
            (.menu, pad.buttonMenu), (.options, pad.buttonOptions), (.leftStick, pad.leftThumbstickButton), (.rightStick, pad.rightThumbstickButton),
        ]
        state.buttons = Set(inputs.filter { $0.1?.isPressed == true }.map(\.0))
        apply(state, over: min(link.targetTimestamp - link.timestamp, 0.05))
    }

    /// Sends what has changed, and moves the mouse for as long as the right stick is held.
    func apply(_ state: State, over seconds: TimeInterval) {
        var wanted = Set(state.buttons.compactMap { Self.keys[$0] })
        // A stick is a key once it is well over, so that a resting or loose one presses nothing.
        if state.move.dy > 0.4 { wanted.insert(.key(0x1A, "w")) }
        if state.move.dy < -0.4 { wanted.insert(.key(0x16, "s")) }
        if state.move.dx < -0.4 { wanted.insert(.key(0x04, "a")) }
        if state.move.dx > 0.4 { wanted.insert(.key(0x07, "d")) }
        for output in held.subtracting(wanted) { send(output, down: false) }
        for output in wanted.subtracting(held) { send(output, down: true) }
        held = wanted
        let far = hypot(state.look.dx, state.look.dy)
        guard far > 0.12, seconds > 0 else { return }
        let speed = 1400 * min(far, 1) * CGFloat(seconds)        // points a second at full tilt, gentler near the middle
        screen?.padMove(dx: state.look.dx * speed, dy: -state.look.dy * speed)
    }

    private func send(_ output: Output, down: Bool) {
        switch output {
        case .key(let hid, let character): screen?.padKey(hid, character, down: down)
        case .mouse(let button): screen?.padButton(button, down: down)
        }
    }
}
