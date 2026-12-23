import GameController
import UIKit

/// The mouse locked to this app, so that its movements reach the Mac as movements and not as places.
/// iPadOS only allows that to a screen that fills the display, so the Mac's picture moves here while it lasts.
final class GameMouse: UIViewController {
    private weak var screen: ScreenView?
    private var before: UIView?
    private var mouse: GCMouse?
    private let done = UIButton(configuration: .borderedProminent())

    static var isPlugged: Bool { GCMouse.current != nil }

    static func show(over screen: ScreenView) {
        var top = screen.window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        let controller = GameMouse()
        controller.screen = screen
        controller.modalPresentationStyle = .fullScreen
        top?.present(controller, animated: false)
    }

    override var prefersPointerLocked: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var canBecomeFirstResponder: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        done.configuration?.title = "Stop Mouse Lock"
        done.addAction(UIAction { [weak self] _ in self?.dismiss(animated: false) }, for: .primaryActionTriggered)
        done.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(done)
        NSLayoutConstraint.activate([done.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
                                     done.centerXAnchor.constraint(equalTo: view.centerXAnchor)])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        screen?.layoutPicture()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        before = screen?.away
        screen?.away = view
        view.bringSubviewToFront(done)
        becomeFirstResponder()
        setNeedsUpdateOfPrefersPointerLocked()
        NotificationCenter.default.addObserver(self, selector: #selector(mice), name: .GCMouseDidConnect, object: nil)
        mice()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        NotificationCenter.default.removeObserver(self)
        listen(to: nil)
        screen?.releaseEverything()
        screen?.away = before
    }

    @objc private func mice() { listen(to: GCMouse.current) }

    private func listen(to next: GCMouse?) {
        if let old = mouse?.mouseInput {
            old.mouseMovedHandler = nil
            old.scroll.valueChangedHandler = nil
            for button in [old.leftButton, old.rightButton, old.middleButton] { button?.pressedChangedHandler = nil }
        }
        mouse = next
        guard let input = next?.mouseInput else { return }
        next?.handlerQueue = .main
        input.mouseMovedHandler = { [weak self] _, x, y in
            MainActor.assumeIsolated { self?.screen?.nudgeMac(dx: CGFloat(x), dy: CGFloat(-y)) }
        }
        input.scroll.valueChangedHandler = { [weak self] _, x, y in
            MainActor.assumeIsolated { self?.screen?.wheel(dx: CGFloat(x) * 8, dy: CGFloat(y) * 8) }
        }
        for (button, which) in [(input.leftButton, 0), (input.rightButton, 1), (input.middleButton, 2)] {
            button?.pressedChangedHandler = { [weak self] _, _, down in
                MainActor.assumeIsolated { self?.screen?.pressMac(which == 0 ? .left : which == 1 ? .right : .middle, down: down) }
            }
        }
    }

    // The keyboard still goes to the Mac.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) { screen?.pressesBegan(presses, with: event) }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) { screen?.pressesEnded(presses, with: event) }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) { screen?.pressesCancelled(presses, with: event) }
}
