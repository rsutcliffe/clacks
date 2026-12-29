import SwiftUI

struct SettingsView: View {
    let store: ComputerStore
    @AppStorage("syncsMacs") private var syncsMacs = false
    @AppStorage("needsUnlock") private var needsUnlock = false
    @AppStorage("idleMinutes") private var idleMinutes = 15
    @AppStorage("idleLocks") private var idleLocks = true
    @AppStorage("scrollSpeed") private var scrollSpeed = 1.0
    @AppStorage("followTyping") private var followTyping = false
    @AppStorage("smoothMotion") private var smoothMotion = false
    @AppStorage("travelMode") private var travelMode = false
    @AppStorage("directWireless") private var directWireless = false
    @AppStorage("sizePerApp") private var sizePerApp = false
    @AppStorage("blursPictures") private var blursPictures = false
    @AppStorage("keepsShell") private var keepsShell = true
    @State private var pointer = PointerChoice.saved
    @State private var key: String?
    @State private var toast: Toast?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Ask for Face ID, Touch ID or passcode", isOn: $needsUnlock)
                    Picker("Disconnect when idle", selection: $idleMinutes) {
                        ForEach([5, 15, 30, 60], id: \.self) { Text("After \($0) minutes").tag($0) }
                        Text("Never").tag(0)
                    }
                    if idleMinutes > 0 { Toggle("Lock the Mac when idle", isOn: $idleLocks) }
                } header: { Text("Security") } footer: { Text("Face ID is asked each time you come back to the app; Macs shown in the Files app can be browsed there without it. The idle limit applies to every Mac and takes effect at the next connection. Your Mac's screen is always hidden in the app switcher.") }
                Section {
                    Toggle("Sync Macs with iCloud", isOn: $syncsMacs).onChange(of: syncsMacs) { store.sync() }
                } header: { Text("Your devices") } footer: { Text("Keeps the list of Macs the same on your devices, and which control bar buttons show and in what order, through your own iCloud. Turn it on on each device. Passwords, keys and whether you trust a Mac stay on each device.") }
                Section {
                    Picker("Fingers on the screen", selection: $pointer) {
                        Text("Automatic").tag(PointerChoice.automatic)
                        Text("Touch").tag(PointerChoice.touch)
                        Text("Trackpad").tag(PointerChoice.trackpad)
                    }
                    .onChange(of: pointer) { PointerChoice.save(pointer) }
                } header: { Text("Pointer") } footer: { Text("Automatic moves the pointer like a trackpad on a phone or when a keyboard is attached, and taps where you touch otherwise. The control bar button changes this setting too.") }
                Section {
                    Toggle("Blur Mac pictures", isOn: Binding(get: { blursPictures }, set: { on in
                        Task { if on { blursPictures = true } else if await Owner.confirm("Authenticate to unblur your Macs") { blursPictures = false } }
                    }))
                } header: { Text("Computers screen") } footer: { Text("For when someone else may see this screen. The eye button on a Mac's picture shows or blurs that one, whatever is set here. Showing a picture, or opening a Mac whose picture is blurred, asks for Face ID, Touch ID or your passcode.") }
                Section {
                    Slider(value: $scrollSpeed, in: 0.5...4, step: 0.25) { Text("Scrolling speed") } minimumValueLabel: { Text("Slower") } maximumValueLabel: { Text("Faster") }
                        .accessibilityValue(scrollSpeed.formatted(.number) + " times")
                } header: { Text("Scrolling speed") } footer: { Text(scrollSpeed == 1 ? "Normal: the page keeps up with your finger." : "\(scrollSpeed.formatted(.number)) times normal.") }
                Section {
                    if let key {
                        Button("Copy Key") { UIPasteboard.general.string = key; toast = .success("Key copied") }
                    }
                } header: { Text("This device's SSH key") } footer: {
                    Text("Only needed if a Mac does not accept passwords for Remote Login, or for a jump host. The private half stays on this device, in its security chip where it has one. Add the copied line to the file .ssh/authorized_keys in your home folder on the Mac.")
                }
                Section {
                    Toggle("Remember screen size for each app", isOn: $sizePerApp)
                } header: { Text("Screen size") } footer: { Text("A size you choose is kept for the app in front, and comes back when you pick that app here. Switching apps on the Mac itself changes nothing. Needs the Clacks Helper.") }
                Section {
                    Toggle("Travel mode", isOn: $travelMode)
                } header: { Text("Slow or costly networks") } footer: { Text("Uses less data: half as many pictures a second, lighter colour and a lower limit. Takes effect at the next connection. Needs the Clacks Helper.") }
                Section {
                    Toggle("Smooth motion", isOn: $smoothMotion)
                } header: { Text("Picture") } footer: { Text("Holds a picture for one screen refresh when they arrive bunched, so movement looks steadier at the cost of a little delay. Takes effect at the next connection. Needs the Clacks Helper.") }
                Section {
                    Toggle("Direct wireless", isOn: $directWireless)
                } header: { Text("Away from a network") } footer: { Text("Reaches a paired Mac straight over wireless when no address answers. Turn it on in Clacks Helper too. It can slow ordinary Wi-Fi, so leave it off unless you need it.") }
                Section {
                    Toggle("Keep the shell running with tmux", isOn: $keepsShell)
                } header: { Text("Terminal") } footer: { Text("Where the Mac has tmux, you come back to the same shell after leaving Clacks. Otherwise the shell ends when the connection does. Takes effect the next time a terminal is opened.") }
                OwnShortcutsSection()
                Section { ButtonChooser() } header: { Text("Control bar buttons") } footer: { Text("Drag a row by its handle to move its button. Along the top or bottom, the first row is on the left. The Mac's name, Apps and Close are always there.") }
                Section {
                    Toggle("Zoom to what you type in", isOn: $followTyping)
                } header: { Text("Typing") } footer: { Text("Comes closer to a text box on the Mac when you click in it. Needs the Clacks Helper.") }
                Section("Clipboard") {
                    Text("Command-V brings text you copied on this device to the Mac. To stop being asked each time, choose Allow under Paste from Other Apps in the Settings app.")
                    Link("Open Clacks in Settings", destination: URL(string: UIApplication.openSettingsURLString)!)
                }
                Section("Privacy") {
                    Text("Clacks connects only to the Macs you add. It has no account, no analytics and no server, and collects nothing. With iCloud sync on, the list of Macs is kept in your own iCloud.")
                }
                Section("About") {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    Text("Includes SwiftNIO, SwiftNIO SSH, SwiftNIO Transport Services, Swift Crypto, Swift Atomics, Swift Collections and Swift System, copyright Apple Inc. and the project authors, under the Apache License 2.0.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Link("Read the Apache License 2.0", destination: URL(string: "https://www.apache.org/licenses/LICENSE-2.0")!)
                    Text("""
                    Includes SwiftTerm, under the MIT License.
                    Copyright (c) 2019-2026 Miguel de Icaza
                    Copyright (c) 2017-2019, The xterm.js authors
                    Copyright (c) 2014-2016, SourceLair Private Company
                    Copyright (c) 2012-2013, Christopher Jeffrey
                    Copyright (c) 2016 Ryan L McIntyre (Powerline Extra Symbols flame silhouette)

                    Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

                    The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

                    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
                    """).font(.footnote).foregroundStyle(.secondary)
                }
            }
            // Shows the handles that move the control bar's rows.
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { do { key = try Secrets.sshKeys()[0].publicLine } catch { toast = .failure(error.localizedDescription) } }
        }
        .toast($toast)
    }
}
