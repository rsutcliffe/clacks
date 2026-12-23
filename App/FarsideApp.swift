import LocalAuthentication
import SwiftUI

@main struct FarsideApp: App {
    var body: some Scene {
        WindowGroup { Root() }
            .commandsRemoved()                 // Command-W, Command-N and the rest belong to the Mac
    }
}

struct Root: View {
    @State private var store = ComputerStore()
    @State private var discovery = Discovery()
    @State private var session: Session?
    @State private var isUnlocked = false
    @State private var lockProblem: String?
    @AppStorage("needsUnlock") private var needsUnlock = false
    @Environment(\.scenePhase) private var phase

    private var isLocked: Bool { needsUnlock && !isUnlocked }

    var body: some View {
        ComputersView(store: store, discovery: discovery) { computer in
            let next = Session(computer, store: store)
            session = next
            next.start()
        }
        .fullScreenCover(item: $session) { session in
            ViewerView(session: session) { session.stop(); self.session = nil }
                .overlay { cover }
        }
        .overlay { cover }
        .onChange(of: phase, initial: true) { _, now in
            switch now {
            case .active:
                discovery.start()
                if isLocked { unlock() } else { session?.returnToScreen() }
            case .background:
                discovery.stop()
                session?.leaveScreen()
                isUnlocked = false
            default: session?.screen.releaseEverything()           // a key held while Control Centre opens would stay down
            }
        }
        .onChange(of: isUnlocked) { if isUnlocked { session?.returnToScreen() } }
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
                        Button("Unlock Farside", action: unlock).prominent().controlSize(.large)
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
