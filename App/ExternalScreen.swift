import FastLink
import SwiftUI
import UIKit

/// A monitor plugged into the iPad. The Mac's picture fills it, and the iPad becomes the trackpad.
@MainActor @Observable final class ExternalDisplay {
    static let shared = ExternalDisplay()
    /// The monitor's view, while one is connected and offered to the app.
    var stage: StageView? { didSet { apply() } }
    /// The screen being looked at. With several windows, the last one opened has the monitor.
    var screen: ScreenView? { didSet { if oldValue !== screen { oldValue?.away = nil; apply() } } }
    /// Nothing of the Mac's is left on the monitor while the app is locked or away.
    var isCovered = false { didSet { stage?.alpha = isCovered ? 0 : 1 } }
    var isShowing: Bool { stage != nil && screen != nil }

    private func apply() {
        stage?.screen = screen
        stage?.alpha = isCovered ? 0 : 1
        screen?.away = stage
    }
}

final class StageView: UIView {
    weak var screen: ScreenView?
    override func layoutSubviews() {
        super.layoutSubviews()
        screen?.layoutPicture()
    }
}

/// Named in the app's settings for iPadOS 26, and registered by the viewer from iPadOS 27.
@objc(ExternalDisplayDelegate) final class ExternalDisplayDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let stage = StageView()
        stage.backgroundColor = .black
        let controller = UIViewController()
        controller.view = stage
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        window.isHidden = false
        self.window = window
        ExternalDisplay.shared.stage = stage
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        if ExternalDisplay.shared.stage === window?.rootViewController?.view { ExternalDisplay.shared.stage = nil }
        window = nil
    }
}

/// From iPadOS 27 a monitor is only offered to a screen that asks for it.
struct ExternalDisplayRequest: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Asker { Asker() }
    func updateUIViewController(_ controller: Asker, context: Context) {}

    final class Asker: UIViewController {
        // A Mac puts a window on any of its screens without being asked.
        #if !targetEnvironment(macCatalyst) && !os(visionOS)
        private var registration: AnyObject?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard #available(iOS 27, *), registration == nil else { return }
            let scene = UISceneConfiguration(name: "External", sessionRole: .windowExternalDisplayNonInteractive)
            scene.delegateClass = ExternalDisplayDelegate.self
            registration = registerSceneAccessory(.externalNonInteractive(sceneConfiguration: scene))
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            if #available(iOS 27, *), let held = registration as? UISceneAccessoryRegistration { unregisterSceneAccessory(held); registration = nil }
        }
        #endif
    }
}

// MARK: Shortcut buttons

struct Shortcut: Identifiable {
    let id: String, title: String, symbol: String, hid: Int
    var modifiers: KeyModifiers = []
    var character = ""

    static let all: [Shortcut] = [
        Shortcut(id: "spotlight", title: "Spotlight", symbol: "magnifyingglass", hid: 0x2C, modifiers: .command, character: " "),
        Shortcut(id: "mission", title: "Mission Control", symbol: "rectangle.3.group", hid: 0x52, modifiers: .control),
        Shortcut(id: "nextApp", title: "Next app", symbol: "square.stack", hid: 0x2B, modifiers: .command),
        Shortcut(id: "left", title: "Desktop left", symbol: "arrow.left.square", hid: 0x50, modifiers: .control),
        Shortcut(id: "right", title: "Desktop right", symbol: "arrow.right.square", hid: 0x4F, modifiers: .control),
        Shortcut(id: "copy", title: "Copy", symbol: "doc.on.doc", hid: 0x06, modifiers: .command, character: "c"),
        Shortcut(id: "paste", title: "Paste", symbol: "doc.on.clipboard", hid: 0x19, modifiers: .command, character: "v"),
        Shortcut(id: "undo", title: "Undo", symbol: "arrow.uturn.backward", hid: 0x1D, modifiers: .command, character: "z"),
        Shortcut(id: "cut", title: "Cut", symbol: "scissors", hid: 0x1B, modifiers: .command, character: "x"),
        Shortcut(id: "redo", title: "Redo", symbol: "arrow.uturn.forward", hid: 0x1D, modifiers: [.command, .shift], character: "z"),
        Shortcut(id: "selectAll", title: "Select all", symbol: "selection.pin.in.out", hid: 0x04, modifiers: .command, character: "a"),
        Shortcut(id: "save", title: "Save", symbol: "square.and.arrow.down", hid: 0x16, modifiers: .command, character: "s"),
        Shortcut(id: "find", title: "Find", symbol: "text.magnifyingglass", hid: 0x09, modifiers: .command, character: "f"),
        Shortcut(id: "newTab", title: "New tab", symbol: "plus.square", hid: 0x17, modifiers: .command, character: "t"),
        Shortcut(id: "close", title: "Close window", symbol: "xmark.square", hid: 0x1A, modifiers: .command, character: "w"),
        Shortcut(id: "quit", title: "Quit app", symbol: "power", hid: 0x14, modifiers: .command, character: "q"),
        Shortcut(id: "screenshot", title: "Screenshot", symbol: "camera.viewfinder", hid: 0x22, modifiers: [.command, .shift], character: "5"),
        Shortcut(id: "escape", title: "Escape", symbol: "escape", hid: 0x29),
        Shortcut(id: "return", title: "Return", symbol: "return", hid: 0x28),
    ]
    static let usual = "spotlight,mission,nextApp,left,right,copy,paste,undo"
}

/// Shown on the iPad while the Mac is on the monitor. Which buttons it has is the person's choice.
struct ShortcutDeck: View {
    let session: Session
    @AppStorage("deck") private var chosen = Shortcut.usual
    @AppStorage("ownShortcuts") private var own = ""

    private var ids: Set<String> { Set(chosen.split(separator: ",").map(String.init)) }

    var body: some View {
        VStack(spacing: 14) {
            Text("Your Mac is on the other screen. Use this one as its trackpad.").font(.footnote).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 10)], spacing: 10) {
                ForEach(Shortcut.all.filter { ids.contains($0.id) } + OwnShortcut.load(own).map(\.shortcut)) { shortcut in
                    Button { session.screen.tapKey(shortcut.hid, shortcut.modifiers, character: shortcut.character) } label: { face(shortcut.title, shortcut.symbol) }
                        .buttonStyle(.plain).disabled(session.isViewOnly)
                }
                Menu {
                    ForEach(Shortcut.all) { shortcut in
                        Toggle(shortcut.title, systemImage: shortcut.symbol, isOn: Binding(get: { ids.contains(shortcut.id) }, set: { on in
                            var next = ids
                            if on { next.insert(shortcut.id) } else { next.remove(shortcut.id) }
                            chosen = Shortcut.all.map(\.id).filter(next.contains).joined(separator: ",")
                        }))
                    }
                } label: { face("Choose buttons", "slider.horizontal.3") }
                    .menuActionDismissBehavior(.disabled).buttonStyle(.plain)
            }
        }
        .padding(16)
        .frame(maxWidth: 620)
        .background(.regularMaterial, in: .rect(cornerRadius: 22))
        .padding(20)
    }

    private func face(_ title: String, _ symbol: String) -> some View {
        VStack(spacing: 6) { Image(systemName: symbol).font(.title3); Text(title).font(.caption.weight(.medium)) }
            .frame(maxWidth: .infinity, minHeight: 64)
            .background(.primary.opacity(0.1), in: .rect(cornerRadius: 12))
            .contentShape(.rect)
    }
}
