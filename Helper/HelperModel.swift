import AppKit
import FastLink
import Observation
import ServiceManagement

struct PairedDevice: Codable, Identifiable, Equatable {
    var name: String
    var added: Date
    var key: PairedKey
    var id: Data { key.id }
}

@MainActor @Observable final class HelperModel {
    enum Pairing: Equatable { case closed, waiting, compare(code: String, device: String), message(String) }

    private(set) var devices: [PairedDevice] = []
    private(set) var status = FastServerStatus()
    private(set) var pairing = Pairing.closed
    private(set) var problem: String?
    private(set) var hasMicDriver = MicDriver.isInstalled
    private var micProblem: String?

    func setMicDriver(_ install: Bool) {
        micProblem = install ? MicDriver.install() : MicDriver.remove()
        hasMicDriver = MicDriver.isInstalled
        problem = micProblem
    }
    private(set) var canSee = CGPreflightScreenCaptureAccess()
    private(set) var canControl = AXIsProcessTrusted()
    private(set) var displays: [(id: CGDirectDisplayID, name: String)] = []
    var display: CGDirectDisplayID { didSet { UserDefaults.standard.set(Int(display), forKey: "display"); chosen.set(display); server.reconnect() } }

    @ObservationIgnored private var host: PairingHost?
    @ObservationIgnored private var hasLoaded = false
    @ObservationIgnored private let chosen: Chosen
    @ObservationIgnored private let server: FastServer
    private static let account = "paired-devices"

    /// The display to share, readable from the server's queue.
    private final class Chosen: @unchecked Sendable {
        private let lock = NSLock()
        private var id: CGDirectDisplayID
        init(_ id: CGDirectDisplayID) { self.id = id }
        func set(_ next: CGDirectDisplayID) { lock.withLock { id = next } }
        /// A display that has been unplugged gives way to the main one.
        var usable: CGDirectDisplayID { lock.withLock { CGDisplayIsActive(id) != 0 ? id : CGMainDisplayID() } }
    }

    init() {
        let saved = CGDirectDisplayID(UserDefaults.standard.integer(forKey: "display"))
        let chosen = Chosen(saved)
        self.chosen = chosen
        display = chosen.usable
        server = FastServer(serviceName: Host.current().localizedName ?? "Mac") {
            DesktopScreen(display: chosen.usable, options: .init(fitsViewer: UserDefaults.standard.bool(forKey: "fitsViewer"),
                                                                 hidesScreen: UserDefaults.standard.bool(forKey: "hidesScreen"),
                                                                 highRange: UserDefaults.standard.bool(forKey: "highRange")))
        }
        server.onStatus = { [weak self] in self?.status = $0; if $0.framesPerSecond > 0 { self?.problem = nil } }
        server.onProblem = { [weak self] in self?.problem = $0 }
        server.identity = Self.identity()
        server.peerToPeer = directWireless
        try? load()
        refresh()
        restart()
        Task { await takePairingFile() }
    }

    /// An iPad that installed this helper over Remote Login asks to be added. The person at the Mac decides,
    /// because any program running as this user could leave such a file.
    private func takePairingFile() async {
        guard let file = PairingFile.take(from: .applicationSupportDirectory.appending(path: "Farside Helper")) else { return }
        if devices.contains(where: { $0.key == file.key }) { return }       // an update: already allowed
        let alert = NSAlert()
        alert.messageText = "Allow \(file.name.isEmpty ? "this device" : file.name) to see and control this Mac?"
        alert.informativeText = "It asked while installing Clacks Helper over Remote Login. Choose Don't Allow if that was not you."
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Don't Allow")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        change { $0.filter { $0.name != file.name } + [PairedDevice(name: file.name.isEmpty ? "Device" : file.name, added: .now, key: file.key)] }
        opensAtLogin = true
        if !canSee { askToSee() }
        if !canControl { askToControl() }
    }

    /// Both take effect at the next visit.
    var fitsViewer = UserDefaults.standard.bool(forKey: "fitsViewer") { didSet { UserDefaults.standard.set(fitsViewer, forKey: "fitsViewer") } }
    var highRange = UserDefaults.standard.bool(forKey: "highRange") { didSet { UserDefaults.standard.set(highRange, forKey: "highRange") } }
    var hidesScreen = UserDefaults.standard.bool(forKey: "hidesScreen") { didSet { UserDefaults.standard.set(hidesScreen, forKey: "hidesScreen") } }

    var directWireless = UserDefaults.standard.bool(forKey: "directWireless") {
        didSet { UserDefaults.standard.set(directWireless, forKey: "directWireless"); server.peerToPeer = directWireless; restart() }
    }

    var isReady: Bool { canSee && canControl }
    var isConnected: Bool { status.deviceName != nil }

    func refresh() {
        let sawBefore = canSee
        canSee = CGPreflightScreenCaptureAccess()
        canControl = AXIsProcessTrusted()
        displays = NSScreen.screens.compactMap { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID).map { ($0, screen.localizedName) }
        }
        if !displays.contains(where: { $0.id == display }), let first = displays.first { display = first.id }
        if canSee != sawBefore { restart() }
    }

    func askToSee() {
        if !CGRequestScreenCaptureAccess() { openSettings("Privacy_ScreenCapture") }
    }

    func askToControl() {
        // The literal value of kAXTrustedCheckOptionPrompt, which Swift 6 does not let us read safely.
        if !AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) { openSettings("Privacy_Accessibility") }
    }

    private func openSettings(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }

    // MARK: Devices

    /// The certificate for QUIC: made once, then kept. Without it the helper works as before.
    private static func identity() -> QuicIdentity? {
        let account = "quic-identity"
        if let saved = try? Keychain.read(account), let identity = try? JSONDecoder().decode(QuicIdentity.self, from: saved) { return identity }
        guard let made = QuicIdentity.make() else { return nil }
        try? Keychain.write(try? JSONEncoder().encode(made), account)
        return made
    }

    private func restart() { server.start(keys: canSee ? devices.map(\.key) : []) }

    private func load() throws {
        do {
            devices = try Keychain.read(Self.account).map { try JSONDecoder().decode([PairedDevice].self, from: $0) } ?? []
            hasLoaded = true
        } catch { problem = "Your paired devices could not be read. \(error.localizedDescription)"; throw error }
    }

    /// Never writes over a list that could not be read.
    private func change(_ edit: ([PairedDevice]) -> [PairedDevice]) {
        do {
            if !hasLoaded { try load() }
            let next = edit(devices)
            try Keychain.write(try JSONEncoder().encode(next), Self.account)
            devices = next
            problem = nil
            restart()
        } catch { problem = error.localizedDescription }
    }

    func remove(_ device: PairedDevice) { change { $0.filter { $0 != device } } }
    func disconnect() { server.disconnect() }

    func startPairing() {
        let host = PairingHost()
        self.host = host
        pairing = .waiting
        host.onCode = { [weak self, weak host] code in
            guard let self, let host, self.host === host else { return }
            pairing = code.map { .compare(code: $0, device: host.guestName.isEmpty ? "A device" : host.guestName) } ?? .waiting
        }
        host.onFinished = { [weak self, weak host] outcome in
            guard let self, let host, self.host === host else { return }
            self.host = nil
            switch outcome {
            case .paired(let key):
                pairing = .closed
                change { $0 + [PairedDevice(name: host.guestName.isEmpty ? "Device" : host.guestName, added: .now, key: key)] }
            case .cancelled: pairing = .closed
            case .rejected: pairing = .message("Nothing was paired, because the codes did not match.")
            case .expired: pairing = .message("Pairing closed after two minutes. Start again when your iPad is ready.")
            case .tooManyFailures: pairing = .message("Pairing stopped after three failed attempts.")
            case .failed(let why): pairing = .message(why)
            }
        }
        do { try host.start() } catch { self.host = nil; pairing = .message("Pairing could not start: \(error.localizedDescription)") }
    }

    func confirm(_ yes: Bool, code: String) { host?.confirm(yes, code: code) }
    func stopPairing() { host?.stop(); if host == nil { pairing = .closed } }

    // MARK: Open at login

    var opensAtLogin: Bool {
        get { access(keyPath: \.opensAtLogin); return SMAppService.mainApp.status == .enabled }
        set {
            withMutation(keyPath: \.opensAtLogin) {
                do { if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { problem = error.localizedDescription }
                if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
        }
    }
}
