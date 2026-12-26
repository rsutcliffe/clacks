import SwiftUI

/// The control bar's buttons that can be put away. The Mac's name, Apps and Close always stay.
enum BarButton: String, CaseIterable, Identifiable {
    case screen, menus, windows, keys, pointer, lookOnly, zoom, screenSize, paste, copy, microphone, sound, record, lessData, unlockMac, terminal, hide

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
        }
    }

    /// What is saved is what was put away, so a button added later is shown.
    static func hidden(_ saved: String) -> Set<BarButton> { Set(saved.split(separator: ",").compactMap { BarButton(rawValue: String($0)) }) }
}

struct ButtonChooser: View {
    @AppStorage("barHidden") private var saved = ""

    var body: some View {
        ForEach(BarButton.allCases) { button in
            Toggle(isOn: Binding(get: { !BarButton.hidden(saved).contains(button) }, set: { shown in
                var next = BarButton.hidden(saved)
                if shown { next.remove(button) } else { next.insert(button) }
                saved = next.map(\.rawValue).sorted().joined(separator: ",")
            })) {
                // The text's colour, not the tint.
                Label { Text(button.title) } icon: { Image(systemName: button.symbol).foregroundStyle(Color.primary) }
            }
        }
    }
}
