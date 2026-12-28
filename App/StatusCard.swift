import SwiftUI
import Tunnel

/// A connection that can ask to be trusted or signed in to: the Mac's screen, or a shell on it.
@MainActor protocol Visit: AnyObject {
    var computer: Computer { get }
    var phase: Session.Phase { get }
    var endedWords: (title: String, detail: String, button: String) { get }
    func start()
    func trust(_ identity: HostIdentity, jump: Bool)
    func signIn(username: String, password: String)
    func connectUnencrypted()
}

extension Session: Visit {
    var endedWords: (title: String, detail: String, button: String) {
        ("The Mac ended the connection", "Someone chose Disconnect there, or another device connected.", "Connect Again")
    }
}

/// What is shown while there is nothing else to show: waiting, a question, or what went wrong.
struct StatusCard: View {
    let session: any Visit
    let macs: [Computer]
    let open: (Computer) -> Void
    let close: () -> Void
    @State private var username = ""
    @State private var password = ""

    private var asksToTrust: Bool { if case .trust = session.phase { true } else { false } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                content
                if macs.count > 1, !asksToTrust {
                    MacMenu(current: session.computer, macs: macs, open: open) { Label("Switch to Another Mac", systemImage: "desktopcomputer") }.buttonStyle(.bordered).controlSize(.large)
                }
            }
                .padding(28)
                .frame(maxWidth: 460, alignment: .leading)
                .background(Color.card, in: .rect(cornerRadius: 26))
                .padding(20)
                .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .onAppear { username = session.computer.username }
    }

    private func title(_ text: String) -> some View { Text(text).font(.title2.weight(.bold)).fixedSize(horizontal: false, vertical: true) }
    private func detail(_ text: String) -> some View { Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }

    @ViewBuilder private var content: some View {
        switch session.phase {
        case .connecting(let text): waiting(text)
        case .reconnecting, .live: waiting("Reconnecting to \(session.computer.name)")
        case .problem(let text):
            title("Could not connect to \(session.computer.name)")
            detail(text)
            buttons("Try Again") { session.start() }
        case .idle(let minutes):
            title("Disconnected from \(session.computer.name)")
            detail("Clacks was not used for \(minutes) minutes.")
            buttons("Reconnect") { session.start() }
        case .ended:
            title(session.endedWords.title)
            detail(session.endedWords.detail)
            buttons(session.endedWords.button) { session.start() }
        case .unencrypted:
            title("The Mac helper is not reachable")
            detail("Clacks can use Screen Sharing instead, but the secure tunnel is off for this Mac. Others on the network could see your screen and what you type.")
            buttons("Try Again") { session.start() }
            Button("Connect Without Encryption") { session.connectUnencrypted() }.buttonStyle(.bordered).controlSize(.large)
        case .trust(let identity, false, let jump):
            TrustQuestion(identity: identity, jump: jump, computer: session.computer)
            buttons(jump ? "Trust This Jump Host" : "Trust This Mac") { session.trust(identity, jump: jump) }
        case .trust(let identity, true, let jump):
            title(jump ? "The jump host's identity has changed" : "This Mac's identity has changed")
            detail("That happens after its system is reinstalled. It also happens when another computer pretends to be yours. Continue only if you know why it changed.")
            code(identity.fingerprint)
            RowOrStack {
                Button("Close", action: close).prominent()
                Button("Trust the New Identity", role: .destructive) { session.trust(identity, jump: jump) }.buttonStyle(.bordered)
            }.controlSize(.large)
        case .signIn(let why):
            title("Sign in to \(session.computer.name)")
            detail(why ?? "Use the name and password of your account on the Mac.")
            VStack(spacing: 12) {
                field { TextField("User name", text: $username).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled() }
                field { SecureField("Password", text: $password).textContentType(.password).onSubmit(signIn) }
            }
            detail("The password is kept in the Keychain on this device only.")
            buttons("Sign In", action: signIn)
        }
    }

    private func field(_ content: () -> some View) -> some View {
        content().padding(.horizontal, 14).frame(minHeight: 48).background(.primary.opacity(0.1), in: .rect(cornerRadius: 12))
    }
    private func code(_ text: String) -> some View { FingerprintText(text: text) }
    private func signIn() { if !password.isEmpty { session.signIn(username: username, password: password); password = "" } }

    private func waiting(_ text: String) -> some View {
        RowOrStack(spacing: 16) {
            ProgressView()
            Text(text).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
            Button("Cancel", action: close).buttonStyle(.bordered)
        }
    }

    private func buttons(_ title: String, action: @escaping () -> Void) -> some View {
        RowOrStack {
            Button(title, action: action).prominent()
            Button("Close", action: close).buttonStyle(.bordered)
        }.controlSize(.large)
    }
}

/// The first time a Mac, or a jump host, is met: who it is, and how to be certain.
struct TrustQuestion: View {
    let identity: HostIdentity
    let jump: Bool
    let computer: Computer
    @State private var showsFingerprint = false

    var body: some View {
        Text(jump ? "Is this your jump host?" : "Is this your Mac?").font(.title2.weight(.bold)).fixedSize(horizontal: false, vertical: true)
        detail("This is the first secure connection \(jump ? "through \(computer.jump?.host ?? "the jump host")" : "to \(computer.name)").")
        if showsFingerprint {
            detail("Its fingerprint is:")
            FingerprintText(text: identity.fingerprint)
            detail("To be certain, run this on \(jump ? "the jump host" : "the Mac") and check that it shows the same:")
            FingerprintText(text: "ssh-keygen -lf /etc/ssh/ssh_host_\(identity.publicKey.hasPrefix("ssh-ed25519") ? "ed25519" : "ecdsa")_key.pub")
        } else {
            Button("Check Fingerprint") { showsFingerprint = true }.buttonStyle(.bordered).controlSize(.large)
        }
    }

    private func detail(_ text: String) -> some View { Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}

private struct FingerprintText: View {
    let text: String

    var body: some View {
        // One line: wrapping would add a hyphen that is not part of it.
        Text(text).font(.callout.monospaced()).lineLimit(1).minimumScaleFactor(0.5).textSelection(.enabled).padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.07), in: .rect(cornerRadius: 12))
    }
}
