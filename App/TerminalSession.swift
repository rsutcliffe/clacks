import Observation
import SwiftTerm
import SwiftUI
import Tunnel

/// One visit to a shell on a Mac, over SSH.
@MainActor @Observable final class TerminalSession: NSObject, Identifiable, Visit {
    private(set) var computer: Computer
    private(set) var phase = Session.Phase.connecting("Connecting")
    /// SwiftTerm's view, kept here so that what was on it stays through a reconnect.
    let view = TerminalView(frame: .zero)
    /// Set while the app's lock or privacy cover is up. A hardware keyboard would otherwise type behind it.
    var isBlocked = false { didSet { takeKeyboard() } }

    @ObservationIgnored private let store: ComputerStore
    @ObservationIgnored private let used: () -> Void
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var tunnel: SSHTunnel?
    @ObservationIgnored private var shell: Shell?
    @ObservationIgnored private var drops = 0
    @ObservationIgnored private var size = (columns: 80, rows: 24)
    @ObservationIgnored private var sizeAtPinch: CGFloat = 0

    static let textSizes: ClosedRange<CGFloat> = 8...32

    /// `used` is told of typing, so that the screen underneath does not count the person as gone.
    init(_ computer: Computer, store: ComputerStore, used: @escaping () -> Void = {}) {
        self.computer = computer
        self.store = store
        self.used = used
        super.init()
        view.terminalDelegate = self
        let saved = UserDefaults.standard.double(forKey: "terminalTextSize")
        setTextSize(saved > 0 ? saved : 14)
        view.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched)))
    }

    var endedWords: (title: String, detail: String, button: String) {
        ("The shell ended", "Nothing is running in it any more.", "Open Again")
    }

    /// How long to wait before going back after a drop. Nil once it has dropped too often to keep trying.
    nonisolated static func retryDelay(after drops: Int) -> Double? { drops < 6 ? min(8, pow(2, Double(drops))) : nil }

    func start() {
        stopWork()
        phase = .connecting("Connecting to \(computer.name)")
        work = Task { [weak self] in await self?.run() }
    }

    func stop() {
        stopWork()
        view.resignFirstResponder()
        view.updateUiClosed()
    }

    /// Back from the background: the system may have dropped the connection while the app was away.
    func returnToScreen() {
        if phase == .reconnecting { start() } else { takeKeyboard() }
    }

    func trust(_ identity: HostIdentity, jump: Bool) {
        save { if jump { $0.jumpIdentity = identity } else { $0.identity = identity } }
        start()
    }

    func signIn(username: String, password: String) {
        save { $0.username = username.trimmingCharacters(in: .whitespaces) }
        do { try Secrets.setPassword(password, computer.id) } catch { phase = .problem(error.localizedDescription); return }
        if FilesShare.isOffered, computer.showsInFiles == true {
            let mac = computer
            Task { try? await FilesShare.update(mac) }
        }
        start()
    }

    func connectUnencrypted() {}                        // a shell is only ever inside SSH

    private func save(_ change: (inout Computer) -> Void) {
        // Changed on the Computers screen, maybe in another window, since this visit began.
        var next = store.computers.first { $0.id == computer.id } ?? computer
        change(&next)
        computer = next
        do { try store.save(next) } catch { phase = .problem("This change could not be saved: \(error.localizedDescription)") }
    }

    private func stopWork() {
        work?.cancel()
        work = nil
        shell?.close()
        shell = nil
        tunnel?.close()
        tunnel = nil
    }

    private func run() async {
        do {
            let password = try Secrets.password(computer.id)
            if computer.sshSignIn == .password, password == nil || computer.username.isEmpty { phase = .signIn(nil); return }
            let tunnel = try await HelperSetup.reach(computer, password: password)
            if Task.isCancelled { return tunnel.close() }
            self.tunnel = tunnel
            let keeping = UserDefaults.standard.object(forKey: "keepsShell") as? Bool ?? true
            let shell = try await tunnel.shell(columns: size.columns, rows: size.rows, keeping: keeping)
            if Task.isCancelled { return shell.close() }
            self.shell = shell
            shell.resize(columns: size.columns, rows: size.rows)        // the view may have been laid out meanwhile
            view.feed(text: "\u{1b}c")                                  // nothing is left over from the shell before
            phase = .live
            takeKeyboard()
            let wentLive = Date.now
            do {
                while true {
                    let data = try await shell.read()
                    view.feed(byteArray: ArraySlice(data))
                }
            } catch {
                if Task.isCancelled { return }
                if shell.exited { phase = .ended; view.resignFirstResponder(); return }
                // The connection went. Away from the screen it waits, and on screen it starts again, more slowly each time.
                if Date.now.timeIntervalSince(wentLive) > 10 { drops = 0 }
                guard let delay = Self.retryDelay(after: drops) else {
                    drops = 0
                    view.resignFirstResponder()
                    phase = .problem("The connection keeps dropping.")
                    return
                }
                drops += 1
                phase = .reconnecting
                try? await Task.sleep(for: .seconds(delay))
                if !Task.isCancelled, UIApplication.shared.applicationState == .active { start() }
            }
        } catch {
            if Task.isCancelled { return }
            view.resignFirstResponder()
            phase = switch error {
            case TunnelError.newHost(let identity): .trust(identity, changed: false)
            case TunnelError.changedHost(let identity): .trust(identity, changed: true)
            case TunnelError.newJumpHost(let identity): .trust(identity, changed: false, jump: true)
            case TunnelError.changedJumpHost(let identity): .trust(identity, changed: true, jump: true)
            case TunnelError.signInRefused(keyTried: false): .signIn(error.localizedDescription)
            default: .problem(error.localizedDescription)
            }
        }
    }

    private func takeKeyboard() {
        if isBlocked || phase != .live { view.resignFirstResponder() } else if view.window != nil { view.becomeFirstResponder() }
    }

    private func setTextSize(_ points: CGFloat) {
        let points = min(max(points.rounded(), Self.textSizes.lowerBound), Self.textSizes.upperBound)
        guard view.font.pointSize != points else { return }
        view.font = .monospacedSystemFont(ofSize: points, weight: .regular)
    }

    @objc private func pinched(_ pinch: UIPinchGestureRecognizer) {
        switch pinch.state {
        case .began: sizeAtPinch = view.font.pointSize
        case .changed: setTextSize(sizeAtPinch * pinch.scale)
        case .ended: UserDefaults.standard.set(Double(view.font.pointSize), forKey: "terminalTextSize")
        default: break
        }
    }

    /// Only web links. A program on the Mac must not open other apps here.
    static func mayOpen(_ link: String) -> URL? {
        guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
        return url
    }
}

// The clipboard is left to SwiftTerm's defaults, which let the Mac neither read nor write this device's.
extension TerminalSession: TerminalViewDelegate {
    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        guard !isBlocked else { return }
        used()
        shell?.write(Data(data))
    }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard newCols > 0, newRows > 0 else { return }
        size = (newCols, newRows)
        shell?.resize(columns: newCols, rows: newRows)
    }
    func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
        if let url = Self.mayOpen(request.link) { UIApplication.shared.open(url) }
    }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
