import FastLink
import SwiftUI

/// A keyboard shortcut the person made, to send to the Mac with one tap.
struct OwnShortcut: Codable, Identifiable, Equatable {
    var id = UUID()
    var title = ""
    var key = "A"
    var modifiers = KeyModifiers.command.rawValue

    /// The keys that can be chosen: name, place on the keyboard, and what it types.
    static let keys: [(name: String, hid: Int, character: String)] =
        "abcdefghijklmnopqrstuvwxyz".enumerated().map { (String($0.element).uppercased(), 0x04 + $0.offset, String($0.element)) }
        + "1234567890".enumerated().map { (String($0.element), 0x1E + $0.offset, String($0.element)) }
        + [("Space", 0x2C, " "), ("Return", 0x28, ""), ("Tab", 0x2B, ""), ("Escape", 0x29, ""), ("Delete", 0x2A, ""),
           ("-", 0x2D, "-"), ("=", 0x2E, "="), ("[", 0x2F, "["), ("]", 0x30, "]"), (";", 0x33, ";"), ("'", 0x34, "'"),
           (",", 0x36, ","), (".", 0x37, "."), ("/", 0x38, "/"),
           ("Left arrow", 0x50, ""), ("Right arrow", 0x4F, ""), ("Up arrow", 0x52, ""), ("Down arrow", 0x51, "")]
        + (1...12).map { ("F\($0)", 0x39 + $0, "") }

    static let marks: [(KeyModifiers, String, String)] = [(.control, "⌃", "Control"), (.option, "⌥", "Option"), (.shift, "⇧", "Shift"), (.command, "⌘", "Command")]

    var combination: String { Self.marks.filter { KeyModifiers(rawValue: modifiers).contains($0.0) }.map(\.1).joined() + key }
    var name: String { title.isEmpty ? combination : title }

    var shortcut: Shortcut {
        let found = Self.keys.first { $0.name == key } ?? Self.keys[0]
        return Shortcut(id: id.uuidString, title: name, symbol: "keyboard", hid: found.hid, modifiers: KeyModifiers(rawValue: modifiers), character: found.character)
    }

    static func load(_ saved: String) -> [OwnShortcut] { (try? JSONDecoder().decode([OwnShortcut].self, from: Data(saved.utf8))) ?? [] }
    static func save(_ list: [OwnShortcut]) -> String { (try? JSONEncoder().encode(list)).map { String(decoding: $0, as: UTF8.self) } ?? "" }
}

/// The list in Settings.
struct OwnShortcutsSection: View {
    @AppStorage("ownShortcuts") private var saved = ""
    @State private var adding: OwnShortcut?

    var body: some View {
        Section {
            ForEach(OwnShortcut.load(saved)) { one in
                HStack {
                    LabeledContent(one.name, value: one.combination)
                    Button("Delete \(one.name)", systemImage: "trash", role: .destructive) { saved = OwnShortcut.save(OwnShortcut.load(saved).filter { $0.id != one.id }) }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
            Button("Add Shortcut") { adding = OwnShortcut() }
                // On the button, not the section: a section hands it to every row, and they fight over it.
                .sheet(item: $adding) { first in OwnShortcutEditor(shortcut: first) { saved = OwnShortcut.save(OwnShortcut.load(saved) + [$0]) } }
        } header: { Text("Your keyboard shortcuts") } footer: { Text("They are under Apps on the control bar, in Mac shortcuts.") }
    }
}

private struct OwnShortcutEditor: View {
    @State var shortcut: OwnShortcut
    let add: (OwnShortcut) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name (optional)", text: $shortcut.title)
                }
                Section {
                    ForEach(OwnShortcut.marks, id: \.2) { mark, symbol, name in
                        Toggle("\(symbol) \(name)", isOn: Binding(get: { KeyModifiers(rawValue: shortcut.modifiers).contains(mark) }, set: { on in
                            var next = KeyModifiers(rawValue: shortcut.modifiers)
                            if on { next.insert(mark) } else { next.remove(mark) }
                            shortcut.modifiers = next.rawValue
                        }))
                    }
                    Picker("Key", selection: $shortcut.key) { ForEach(OwnShortcut.keys, id: \.name) { Text($0.name).tag($0.name) } }
                } footer: { Text("Sends \(shortcut.combination) to the Mac.") }
            }
            .navigationTitle("New Shortcut")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Add") { add(shortcut); dismiss() } }
            }
        }
    }
}
