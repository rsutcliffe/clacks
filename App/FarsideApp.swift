import LocalAuthentication
import SwiftUI

@main struct FarsideApp: App {
    /// One list of Macs for every window, so that none saves over another's changes.
    #if DEBUG
    @State private var store = TestLaunch.store()
    #else
    @State private var store = ComputerStore()
    #endif
    @UIApplicationDelegateAdaptor private var menuBar: MenuBarDelegate

    var body: some Scene {
        WindowGroup(for: MacWindow.self) { $opened in Root(store: store, opened: opened) }
            .commandsRemoved()                 // Command-W, Command-N and the rest belong to the Mac
    }
}

/// What a further window was opened for.
struct MacWindow: Hashable, Codable {
    var mac: UUID
    /// Above 0 for a window that shows another of the Mac's screens beside the first.
    var number = 0
    var display: UInt32?
}

struct Root: View {
    let store: ComputerStore
    var opened: MacWindow?
    @State private var hasOpened = false
    @State private var discovery = Discovery()
    @State private var session: Session?
    /// A shell, on its own or over the screen being viewed.
    @State private var terminal: TerminalSession?
    /// The Mac whose files are being searched.
    @State private var finding: Computer?
    @State private var isUnlocked = false
    @State private var lockProblem: String?
    /// Asked for while locked. Opened once the person has been recognised.
    @State private var waiting: Computer?
    @State private var toast: Toast?
    @AppStorage("needsUnlock") private var needsUnlock = false
    @AppStorage("blursPictures") private var blursByDefault = false
    @Environment(\.scenePhase) private var phase

    private var isLocked: Bool { needsUnlock && !isUnlocked }

    var body: some View {
        ComputersView(store: store, discovery: discovery, isCovered: session != nil || terminal != nil || finding != nil, connect: open, terminal: openTerminal, files: openFiles)
        // Not `item:`, which would close and open the whole screen again when switching Macs.
        .fullScreenCover(isPresented: Binding(get: { session != nil || terminal != nil || finding != nil }, set: { if !$0 { close() } })) {
            ZStack {
                Color(red: 0.055, green: 0.06, blue: 0.075).ignoresSafeArea()
                if let session {
                    ViewerView(session: session, macs: store.computers, open: open, close: close, openTerminal: { openTerminal(session.computer) })
                        .id(session.id).accessibilityHidden(terminal != nil)
                }
                if let finding { FindFilesScreen(computer: finding, close: close) }
                if let terminal { TerminalScreen(session: terminal, close: closeTerminal).id(terminal.id) }
            }
            .overlay { cover }
        }
        .overlay { cover }
        .toast($toast)
        // Asked for by a shortcut or the widget. The first window takes it.
        .onChange(of: Demand.shared.wanted, initial: true) { _, wanted in
            guard let wanted else { return }
            Demand.shared.wanted = nil
            switch wanted {
            case .connect(let id):
                if let computer = store.computers.first(where: { $0.id == id }) { open(computer) } else { toast = .failure("That Mac is no longer in the list.") }
            case .wake(let id):
                if let computer = store.computers.first(where: { $0.id == id }), computer.hardwareAddresses?.isEmpty == false {
                    Session.wake(computer, among: store.computers)
                    toast = .success("Asked \(computer.name) to wake")
                } else { toast = .failure("Connect to that Mac once, so that Clacks learns how to wake it.") }
            }
        }
        // Another app's share sheet, "Copy to Clacks".
        .onOpenURL { url in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard url.isFileURL, let kept = Outbox.keep(url) else { return }
            if url.path.contains("/Inbox/") { try? FileManager.default.removeItem(at: url) }
            Outbox.shared.add(kept)
            if let session { session.sendWaiting() } else { toast = .success("Open a Mac to send \(kept.lastPathComponent) to it") }
        }
        .onChange(of: isLocked || phase == .background, initial: true) { _, hidden in ExternalDisplay.shared.isCovered = hidden }
        .onChange(of: isLocked || phase != .active, initial: true) { _, hidden in session?.screen.isBlocked = hidden; terminal?.isBlocked = hidden }
        .onChange(of: phase, initial: true) { _, now in
            switch now {
            case .active:
                store.sync()
                discovery.start()
                if isLocked { unlock() } else { session?.returnToScreen(); terminal?.returnToScreen() }
                if !hasOpened, let computer = store.computers.first(where: { $0.id == opened?.mac }) { open(computer) }
                hasOpened = true
            case .background:
                discovery.stop()
                session?.leaveScreen()
                isUnlocked = false
            default: session?.screen.releaseEverything()           // a key held while Control Centre opens would stay down
            }
        }
        .onChange(of: session?.phase) { _, now in if case .idle = now { closeTerminal() } }
        .onChange(of: isUnlocked) {
            guard isUnlocked else { return }
            if let next = waiting { waiting = nil; open(next) } else { session?.returnToScreen(); terminal?.returnToScreen() }
        }
    }

    /// Opening a blurred Mac would show what the blur hides, so it asks first. So does a Mac that another
    /// device has pointed somewhere else, before any password goes there.
    private func allowed(_ computer: Computer, then run: @escaping (Computer) -> Void) {
        let moved = computer.movedElsewhere == true
        guard moved || (computer.isBlurred(byDefault: blursByDefault) && computer.id != session?.computer.id) else { return run(computer) }
        Task {
            guard await Owner.confirm(moved ? "Authenticate to use the new address of \(computer.name): \(computer.host)" : "Authenticate to open \(computer.name)") else { return }
            var next = computer
            if moved {
                next.movedElsewhere = nil
                do { try store.save(next) } catch { toast = .failure("This change could not be saved: \(error.localizedDescription)") }
            }
            run(next)
        }
    }

    /// Also switches: the last Mac is let go before the next is asked.
    private func open(_ computer: Computer) {
        guard !isLocked else { waiting = computer; return }
        allowed(computer) { show($0) }
    }

    private func show(_ computer: Computer) {
        closeTerminal()
        finding = nil
        session?.stop()
        let next = Session(computer, store: store, window: opened?.number ?? 0, display: computer.id == opened?.mac ? opened?.display : nil)
        session = next
        next.start()
    }

    private func close() { closeTerminal(); finding = nil; session?.stop(); session = nil }

    private func openFiles(_ computer: Computer) {
        guard !isLocked else { return }
        allowed(computer) { finding = $0 }
    }

    private func openTerminal(_ computer: Computer) {
        guard !isLocked, terminal == nil else { return }
        allowed(computer) { showTerminal($0) }
    }

    private func showTerminal(_ computer: Computer) {
        guard terminal == nil else { return }
        let screen = session?.screen
        screen?.isAside = true
        UIMenuSystem.main.setNeedsRebuild()
        let next = TerminalSession(computer, store: store) { screen?.lastUse = .now }
        terminal = next
        next.start()
    }

    private func closeTerminal() {
        guard terminal != nil else { return }
        terminal?.stop()
        terminal = nil
        session?.screen.isAside = false
        UIMenuSystem.main.setNeedsRebuild()
    }

    /// Hides the Mac's screen in the app switcher, and until the person has been recognised.
    @ViewBuilder private var cover: some View {
        if isLocked || phase != .active {
            ZStack {
                Rectangle().fill(.background).ignoresSafeArea()
                VStack(spacing: 16) {
                    Image(systemName: isLocked ? "lock.fill" : "macbook.and.ipad").font(.system(size: 44)).foregroundStyle(.secondary)
                    if isLocked, phase == .active {
                        if let lockProblem { Text(lockProblem).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                        Button("Unlock Clacks", action: unlock).prominent().controlSize(.large)
                    }
                }.padding(40)
            }
        }
    }

    private func unlock() {
        Task {
            do {
                // Falls back to the device passcode, so a covered camera never locks anyone out.
                isUnlocked = try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Show and control your Macs")
                lockProblem = nil
            } catch LAError.passcodeNotSet {
                needsUnlock = false            // nothing to check against any more
            } catch LAError.userCancel, LAError.systemCancel, LAError.appCancel {
            } catch { lockProblem = error.localizedDescription }
        }
    }
}
