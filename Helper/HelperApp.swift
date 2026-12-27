import Combine
import FastLink
import SwiftUI

@main struct HelperApp: App {
    init() {
        let arguments = CommandLine.arguments
        if arguments.contains("--check-display") { VirtualDisplay.check(makingOne: !arguments.contains("--names-only")) }
    }

    @State private var model = HelperModel()
    @State private var updater = Updater()

    var body: some Scene {
        MenuBarExtra {
            Panel(model: model, updater: updater)
        } label: {
            Image(systemName: model.isConnected ? "ipad.landscape.and.arrow.down" : model.isReady ? "ipad.landscape" : "exclamationmark.triangle")
                .accessibilityLabel(model.isConnected ? "Clacks Helper, connected" : "Clacks Helper")
        }
        .menuBarExtraStyle(.window)
    }
}

private struct Panel: View {
    @Bindable var model: HelperModel
    let updater: Updater
    private let refresh = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if !model.isReady { permissions; Divider() }
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            update
            pairing
            if !model.devices.isEmpty { devices }
            Divider()
            if model.displays.count > 1 {
                Picker("Share", selection: $model.display) { ForEach(model.displays, id: \.id) { Text($0.name).tag($0.id) } }
            }
            microphone
            VStack(alignment: .leading) {
                Toggle("Match the iPad's screen shape", isOn: $model.fitsViewer).disabled(VirtualDisplay.missing != nil)
                if VirtualDisplay.missing != nil { Text("This version of macOS no longer supports it.").font(.caption).foregroundStyle(.secondary) }
                Toggle("Send high dynamic range", isOn: $model.highRange)
                Toggle("Direct wireless, with no network", isOn: $model.directWireless)
                Toggle("Black out this screen while viewed", isOn: $model.hidesScreen)
                if model.hidesScreen { Text("The keyboard and mouse here still work.").font(.caption).foregroundStyle(.secondary) }
            }
            notifications
            HStack {
                Toggle("Open at login", isOn: $model.opensAtLogin)
                Spacer()
                Button("Check for Updates") { Task { await updater.check(asked: true) } }.disabled(updater.isBusy)
                Button("Quit") { NSApp.terminate(nil) }
            }
            Text("Version \(Updater.running.version) (build \(String(Updater.running.build)))").font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 380)
        .onAppear { model.refresh() }
        .onReceive(refresh) { _ in model.refresh() }
    }

    private var microphone: some View {
        HStack {
            VStack(alignment: .leading) {
                Text("Clacks Microphone")
                Text(model.hasMicDriver ? "Apps here can hear your iPad." : "Lets apps here hear your iPad. Sound stops for a moment.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(model.hasMicDriver ? "Remove" : "Install") { model.setMicDriver(!model.hasMicDriver) }
                .accessibilityLabel(model.hasMicDriver ? "Remove Clacks Microphone" : "Install Clacks Microphone")
        }
    }

    @ViewBuilder private var update: some View {
        if let release = updater.available {
            HStack {
                Text("Version \(release.version) is available.")
                Spacer()
                Button("Update") { Task { await updater.install() } }.buttonStyle(.borderedProminent).disabled(updater.isBusy || model.isConnected)
            }
        }
        if let message = updater.message { Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    }

    private var notifications: some View {
        HStack {
            Text("This Mac may hold back notifications while viewed. To see them, turn on Allow notifications when mirroring or sharing the display.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Open") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!) }
                .accessibilityLabel("Open notification settings")
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).monospacedDigit().fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if model.isConnected { Button("Disconnect") { model.disconnect() } }
        }
    }

    private var title: String {
        if let name = model.status.deviceName { return "\(name) is viewing this Mac" }
        if !model.isReady { return "Clacks needs your permission" }
        return model.devices.isEmpty ? "Pair your iPad to begin" : "Ready for your iPad"
    }

    private var detail: String {
        guard model.isConnected else { return model.isReady ? "Open Clacks on your iPad to connect." : "Both are needed before your iPad can use this Mac." }
        guard model.status.framesPerSecond > 0 else { return "The screen is still." }
        return String(format: "%d frames a second, %.0f Mbps, %.0f ms behind", model.status.framesPerSecond, model.status.megabitsPerSecond, model.status.ageMs)
    }

    private var permissions: some View {
        VStack(spacing: 8) {
            permission("Show this screen", "Screen Recording", model.canSee, model.askToSee)
            permission("Use the pointer and keyboard", "Accessibility", model.canControl, model.askToControl)
        }
    }

    private func permission(_ what: String, _ setting: String, _ granted: Bool, _ ask: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle").foregroundStyle(granted ? .green : .secondary)
            VStack(alignment: .leading) { Text(what); Text(setting).font(.caption).foregroundStyle(.secondary) }
            Spacer()
            if !granted { Button("Allow", action: ask) }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var pairing: some View {
        switch model.pairing {
        case .closed:
            Button("Pair a Device") { model.startPairing() }.disabled(!model.canSee)
        case .waiting:
            HStack {
                ProgressView().controlSize(.small)
                Text("On your iPad, open this Mac's details and tap Pair with Helper.").fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Cancel") { model.stopPairing() }
            }
        case .compare(let code, let device):
            VStack(alignment: .leading, spacing: 10) {
                Text("Does \(device) show this code?")
                Text(code.prefix(3) + " " + code.suffix(3)).font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
                    .accessibilityLabel(code.map(String.init).joined(separator: " "))
                HStack {
                    Button("Yes, They Match") { model.confirm(true, code: code) }.buttonStyle(.borderedProminent)
                    Button("No") { model.confirm(false, code: code) }
                }
            }
        case .message(let text):
            VStack(alignment: .leading, spacing: 8) {
                Text(text).fixedSize(horizontal: false, vertical: true)
                Button("Pair a Device") { model.startPairing() }
            }
        }
    }

    private var devices: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Paired devices").font(.subheadline.weight(.semibold))
            ForEach(model.devices) { device in
                HStack {
                    VStack(alignment: .leading) {
                        Text(device.name)
                        Text("Paired \(device.added.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Remove") { model.remove(device) }.accessibilityLabel("Remove \(device.name)")
                }
            }
        }
    }
}
