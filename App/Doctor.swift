import FastLink
import SwiftUI

/// What is between this device and the Mac, and what can be done about it.
struct DoctorSheet: View {
    let session: Session
    @Environment(\.dismiss) private var dismiss
    /// Whether the helper's port answers. Only asked when the helper is not the way in.
    @State private var helperAnswers: Bool?

    var body: some View {
        NavigationStack {
            List {
                Section("Connection") {
                    row("Route", session.route.map { $0 == .fast ? "Helper, encrypted" : $0 == .secure ? "Screen Sharing, encrypted" : "Screen Sharing, not encrypted" })
                    row("Picture", session.size.width > 0 ? "\(Int(session.size.width)) by \(Int(session.size.height))".replacing(",", with: "") : nil)
                    row("Helper", HelperSetup.standing(installed: session.computer.helperVersion, bundled: HelperSetup.bundled).rawValue)
                }
                Section("Delay") {
                    row("Reply from the Mac", session.figures.roundTrip.map { "\($0) ms" })
                    row("Mac's screen to this device", session.figures.macDelay.map { "\($0) ms" })
                    row("On this device", session.figures.deviceDelay.map { "\($0) ms" })
                }
                Section("What to fix") {
                    let found = Self.findings(route: session.route, helperAnswers: helperAnswers, inputBlocked: session.inputBlocked,
                                              roundTrip: session.figures.roundTrip, computer: session.computer, bundled: HelperSetup.bundled)
                    if found.isEmpty { Text("Nothing found.") }
                    ForEach(found, id: \.self) { Text($0) }
                }
            }
            .navigationTitle("Connection Doctor")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .task {
            session.measures = true
            if session.route != .fast { helperAnswers = await session.helperAnswers() }
        }
        .onDisappear { session.measures = false }
    }

    private func row(_ name: String, _ value: String?) -> some View { LabeledContent(name, value: value ?? "Not known") }

    static func findings(route: Session.Route?, helperAnswers: Bool?, inputBlocked: Bool, roundTrip: Int?, computer: Computer, bundled: HelperVersion?) -> [String] {
        var found: [String] = []
        if inputBlocked { found.append("Clicks and typing are blocked. On the Mac, open System Settings, Privacy & Security, Accessibility and allow Clacks Helper.") }
        if route != .fast, helperAnswers == false {
            found.append("Clacks Helper does not answer on port \(Session.helperPort). Check that it is installed and open on the Mac, and that the Mac's firewall and your VPN allow that port.")
        }
        if route != .fast, helperAnswers == true { found.append("Clacks Helper answers but did not let this device in. Pair with it again.") }
        if route == .open { found.append("This connection is not encrypted. Turn on the secure tunnel for this Mac, or use Clacks Helper.") }
        if HelperSetup.standing(installed: computer.helperVersion, bundled: bundled) == .older { found.append("The Mac has an older Clacks Helper. Update it in this Mac's settings.") }
        if computer.wakesForNetwork == false { found.append("The Mac will not wake when asked. On the Mac, turn on Wake for network access in System Settings.") }
        if let roundTrip, roundTrip > 150 { found.append("The network is slow to reply. Try Travel mode in Settings, or move closer to the router.") }
        return found
    }
}
