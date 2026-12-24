import SwiftUI

/// The control bar's buttons that can be put away. The Mac's name, Apps and Close always stay.
enum BarButton: String, CaseIterable, Identifiable {
    case screen, keys, pointer, lookOnly, zoom, screenSize, paste, copy, microphone, sound, lessData, unlockMac, hide

    var id: Self { self }
    var title: String {
        switch self {
        case .screen: "Next screen"
        case .keys: "Keys"
        case .pointer: "Touch or trackpad"
        case .lookOnly: "Look only"
        case .zoom: "Zoom"
        case .screenSize: "Screen size"
        case .paste: "Paste"
        case .copy: "Copy"
        case .microphone: "Microphone"
        case .sound: "Sound"
        case .lessData: "Less data"
        case .unlockMac: "Unlock Mac"
        case .hide: "Hide bar"
        }
    }

    /// What is saved is what was put away, so a button added later is shown.
    static func hidden(_ saved: String) -> Set<BarButton> { Set(saved.split(separator: ",").compactMap { BarButton(rawValue: String($0)) }) }
}

struct ButtonChooser: View {
    @AppStorage("barHidden") private var saved = ""

    var body: some View {
        ForEach(BarButton.allCases) { button in
            Toggle(button.title, isOn: Binding(get: { !BarButton.hidden(saved).contains(button) }, set: { shown in
                var next = BarButton.hidden(saved)
                if shown { next.remove(button) } else { next.insert(button) }
                saved = next.map(\.rawValue).sorted().joined(separator: ",")
            }))
        }
    }
}
