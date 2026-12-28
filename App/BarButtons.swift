import SwiftUI

/// The control bar's buttons, in the order they start in. The Mac's name and Close are not among them, and Apps can be moved but not put away.
enum BarButton: String, CaseIterable, Identifiable {
    case screen, menus, windows, keys, pointer, lookOnly, zoom, unlockMac, terminal, apps, screenSize, paste, copy, microphone, record, sound, lessData, hide

    var id: Self { self }
    var title: String {
        switch self {
        case .screen: "Next screen"
        case .menus: "Mac menus"
        case .windows: "Windows"
        case .keys: "Keys"
        case .pointer: "Touch or trackpad"
        case .lookOnly: "Look only"
        case .zoom: "Zoom"
        case .screenSize: "Screen size"
        case .paste: "Paste"
        case .copy: "Copy"
        case .microphone: "Microphone"
        case .sound: "Sound"
        case .record: "Record"
        case .lessData: "Less data"
        case .unlockMac: "Unlock Mac"
        case .terminal: "Terminal"
        case .hide: "Hide bar"
        case .apps: "Apps"
        }
    }

    /// The icon on the bar, at rest.
    var symbol: String {
        switch self {
        case .screen: "display.2"
        case .menus: "filemenu.and.selection"
        case .windows: "macwindow.on.rectangle"
        case .keys: "keyboard"
        case .pointer: "hand.tap"
        case .lookOnly: "eye"
        case .zoom: "plus.magnifyingglass"
        case .screenSize: "textformat.size"
        case .paste: "document.on.clipboard"
        case .copy: "document.on.document"
        case .microphone: "mic.slash"
        case .sound: "speaker.wave.2"
        case .record: "record.circle"
        case .lessData: "gauge.with.dots.needle.33percent"
        case .unlockMac: "lock.open.rotation"
        case .terminal: "apple.terminal"
        case .hide: "arrow.down.right.and.arrow.up.left.circle"
        case .apps: "square.grid.2x2"
        }
    }

    /// What is saved is what was put away, so a button added later is shown.
    static func hidden(_ saved: String) -> Set<BarButton> { Set(parsed(saved)).subtracting([.apps]) }

    /// The buttons that can change places. Hide bar stays beside Close, where it never scrolls away.
    static var movable: [BarButton] { allCases.filter { $0 != .hide } }

    /// The saved order. A button it does not name goes in after the one it starts behind.
    static func ordered(_ saved: String) -> [BarButton] {
        var order: [BarButton] = []
        for button in parsed(saved) where button != .hide && !order.contains(button) { order.append(button) }
        for (index, button) in movable.enumerated() where !order.contains(button) {
            let before = index > 0 ? order.firstIndex(of: movable[index - 1]) : nil
            order.insert(button, at: before.map { $0 + 1 } ?? 0)
        }
        return order
    }

    static func saved(_ buttons: some Sequence<BarButton>) -> String { buttons.map(\.rawValue).joined(separator: ",") }

    private static func parsed(_ saved: String) -> [BarButton] { saved.split(separator: ",").compactMap { BarButton(rawValue: String($0)) } }
}

/// The buttons in their order, each with its switch. In a list they can be dragged by the handle.
struct ButtonChooser: View {
    @AppStorage("barHidden") private var saved = ""
    @AppStorage("barOrder") private var order = ""

    var body: some View {
        ForEach(BarButton.ordered(order)) { row($0) }
            .onMove { from, to in
                var next = BarButton.ordered(order)
                next.move(fromOffsets: from, toOffset: to)
                order = BarButton.saved(next)
            }
        row(.hide).moveDisabled(true)
        if BarButton.ordered(order) != BarButton.movable {
            Button("Reset order", systemImage: "arrow.counterclockwise") { order = "" }
        }
    }

    private func row(_ button: BarButton) -> some View {
        Toggle(isOn: Binding(get: { !BarButton.hidden(saved).contains(button) }, set: { shown in
            var next = BarButton.hidden(saved)
            if shown { next.remove(button) } else { next.insert(button) }
            saved = BarButton.saved(next.sorted { $0.rawValue < $1.rawValue })
        })) {
            // The text's colour, not the tint.
            Label { Text(button.title) } icon: { Image(systemName: button.symbol).foregroundStyle(Color.primary) }
        }
        .disabled(button == .apps)
    }
}
