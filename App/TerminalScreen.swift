import SwiftTerm
import SwiftUI

/// The shell's text, under a bar with the Mac's name.
struct TerminalScreen: View {
    let session: TerminalSession
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(session.computer.name).font(.headline).lineLimit(1)
                Spacer()
                Button("Close", systemImage: "xmark", action: close).buttonStyle(.bordered).accessibilityLabel("Close the terminal")
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
            ZStack {
                TerminalHost(view: session.view)
                    .opacity(session.phase == .live ? 1 : 0)
                    .accessibilityHidden(session.phase != .live)
                if session.phase != .live { StatusCard(session: session, macs: [], open: { _ in }, close: close) }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
    }
}

private struct TerminalHost: UIViewRepresentable {
    let view: TerminalView
    func makeUIView(context: Context) -> TerminalView { view }
    func updateUIView(_ view: TerminalView, context: Context) {}
}
