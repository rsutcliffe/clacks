import SwiftUI

/// The one way this app says how something went. Good news fades after five seconds, and problems stay until closed.
struct Toast: Equatable, Identifiable {
    let id = UUID()
    let text: String
    let isProblem: Bool
    var action: Action?
    struct Action { let title: String; let run: @MainActor () -> Void }
    static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
    static func success(_ text: String) -> Toast { Toast(text: text, isProblem: false) }
    static func failure(_ text: String) -> Toast { Toast(text: text, isProblem: true) }
}

extension View {
    func toast(_ toast: Binding<Toast?>) -> some View { modifier(ToastModifier(toast: toast)) }
}

private struct ToastModifier: ViewModifier {
    @Binding var toast: Toast?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottomTrailing) {
            if let toast {
                HStack(spacing: 12) {
                    Image(systemName: toast.isProblem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    Text(toast.text).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                    if let action = toast.action {
                        Button(action.title) { self.toast = nil; action.run() }
                            .font(.callout.weight(.bold)).padding(.horizontal, 10).frame(minHeight: 32)
                            .background(.white.opacity(0.2), in: .rect(cornerRadius: 9)).buttonStyle(.plain)
                    }
                    if toast.isProblem {
                        Button { self.toast = nil } label: { Image(systemName: "xmark").frame(width: 32, height: 32).contentShape(.rect) }
                            .accessibilityLabel("Close")
                    }
                }
                .foregroundStyle(.white)
                .padding(.leading, 16).padding(.trailing, toast.isProblem ? 8 : 16).padding(.vertical, 12)
                .background(toast.isProblem ? Color(red: 0.70, green: 0.13, blue: 0.11) : Color(red: 0.07, green: 0.42, blue: 0.24), in: .rect(cornerRadius: 14))
                .frame(maxWidth: 420, alignment: .trailing)
                .padding(20)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                .task(id: toast.id) {
                    AccessibilityNotification.Announcement(toast.text).post()
                    guard !toast.isProblem, (try? await Task.sleep(for: .seconds(toast.action == nil ? 5 : 12))) != nil else { return }
                    self.toast = nil
                }
            }
        }
        .animation(.snappy(duration: 0.25), value: toast)
    }
}

extension Color {
    /// The accent, deep enough for white text in light and dark.
    static let coral = Color(red: 0.784, green: 0.247, blue: 0.176)
    static let card = Color(red: 0.13, green: 0.14, blue: 0.16)
}

extension View {
    func prominent() -> some View { buttonStyle(.borderedProminent).tint(.coral) }
}

/// Side by side, or stacked at the accessibility text sizes, where a row has no room for words and a button.
struct RowOrStack<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing)) : AnyLayout(HStackLayout(spacing: spacing))
        layout { content }
    }
}
