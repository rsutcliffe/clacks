import SwiftUI

struct ComputersView: View {
    let store: ComputerStore
    let discovery: Discovery
    let connect: (Computer) -> Void
    let terminal: (Computer) -> Void

    @State private var editing: Computer?
    @State private var showsSettings = false
    @State private var toast: Toast?
    @State private var adding: String?
    @AppStorage("blursPictures") private var blursByDefault = false

    private var nearby: [Discovery.Found] {
        discovery.found.filter { found in !store.computers.contains { $0.name == found.name } }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 36) {
                    if store.computers.isEmpty { welcome } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 270, maximum: 420), spacing: 24)], spacing: 28) {
                            ForEach(store.computers) { computer in
                                Card(computer: computer, picture: store.lastScreen(computer.id), status: Discovery.status(of: computer, in: discovery.found), isBlurred: computer.blursPicture ?? blursByDefault,
                                     connect: { connect(computer) }, edit: { editing = computer }, terminal: { terminal(computer) }, blur: { toggleBlur(computer) }) {
                                    Session.wake(computer, among: store.computers)
                                    toast = .success("Asked \(computer.name) to wake")
                                }
                            }
                        }
                    }
                    if discovery.isBlocked { blocked } else if !nearby.isEmpty { network }
                }
                .padding(.horizontal, 20).padding(.vertical, 16)
                .frame(maxWidth: 1400, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Computers")
            .toolbar {
                ToolbarItem { Button("Settings", systemImage: "gearshape") { showsSettings = true } }
                ToolbarItem(placement: .primaryAction) { Button("Add a Mac", systemImage: "plus") { editing = Computer() } }
            }
        }
        .sheet(item: $editing) { ComputerEditor(store: store, computer: $0) }
        .sheet(isPresented: $showsSettings) { SettingsView() }
        .toast($toast)
    }

    private func toggleBlur(_ computer: Computer) {
        var next = computer
        next.toggleBlur(byDefault: blursByDefault)
        do { try store.save(next) } catch { toast = .failure("This change could not be saved: \(error.localizedDescription)") }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Use your Mac from here").font(.title.weight(.bold))
            Text("On the Mac, open System Settings, General, Sharing. Turn on Screen Sharing and Remote Login. Then add the Mac here.")
                .font(.title3).foregroundStyle(.secondary).frame(maxWidth: 620, alignment: .leading)
            Text(HelperSetup.zip != nil ? "For a faster, smoother picture, tap Install Helper in the Mac's details once you have connected."
                 : "For a faster, smoother picture, get Clacks Helper for the Mac. The link is in the Mac's details.")
                .font(.title3).foregroundStyle(.secondary).frame(maxWidth: 620, alignment: .leading)
            Button("Add a Mac") { editing = Computer() }.prominent().controlSize(.large)
        }
        .padding(.vertical, 24)
    }

    private var blocked: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Clacks cannot look for Macs on this network").font(.headline)
            Text("Turn on Local Network for Clacks in the Settings app.").foregroundStyle(.secondary)
            if let url = URL(string: UIApplication.openSettingsURLString) { Link("Open Settings", destination: url).buttonStyle(.bordered) }
        }
    }

    private var network: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("On this network").font(.title2.weight(.bold))
            VStack(spacing: 0) {
                ForEach(nearby) { found in
                    HStack(spacing: 14) {
                        Image(systemName: "desktopcomputer").font(.title2).foregroundStyle(.secondary).frame(minWidth: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(found.name).font(.body.weight(.medium))
                            Text(services(found)).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if adding == found.id { ProgressView() } else {
                            Button("Add") { add(found) }.buttonStyle(.bordered).accessibilityLabel("Add \(found.name)")
                        }
                    }
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    if found != nearby.last { Divider().padding(.leading, 66) }
                }
            }
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
        }
    }

    private func services(_ found: Discovery.Found) -> String {
        found.hasHelper && found.hasScreenSharing ? "Clacks Helper and Screen Sharing" : found.hasHelper ? "Clacks Helper" : "Screen Sharing"
    }

    private func add(_ found: Discovery.Found) {
        adding = found.id
        Task {
            let host = await Discovery.hostName(of: found)
            adding = nil
            guard let host else { toast = .failure("\(found.name) did not give its address. Add it with the plus button instead."); return }
            editing = Computer(name: found.name, host: host)
        }
    }
}

private struct Card: View {
    let computer: Computer
    let picture: UIImage?
    let status: Discovery.Status?
    let isBlurred: Bool
    let connect: () -> Void
    let edit: () -> Void
    let terminal: () -> Void
    let blur: () -> Void
    let wake: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.supportsMultipleWindows) private var hasWindows
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: connect) {
                Color(red: 0.08, green: 0.09, blue: 0.11)
                    .aspectRatio(1.54, contentMode: .fit)
                    .overlay {
                        if let picture {
                            Image(uiImage: picture).resizable().scaledToFill().blur(radius: isBlurred ? 24 : 0, opaque: true)
                        } else {
                            Image(systemName: "desktopcomputer").font(.system(size: 52, weight: .light)).foregroundStyle(.white.opacity(0.45))
                        }
                    }
                    .clipShape(.rect(cornerRadius: 18))
                    .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(.primary.opacity(0.1)) }
                    .contentShape(.rect(cornerRadius: 18))
            }
            .buttonStyle(.plain)
            .hoverEffect(.lift)
            .accessibilityLabel("Connect to \(computer.name)")
            .contextMenu { if hasWindows { Button("Open in New Window", systemImage: "macwindow.badge.plus") { openWindow(value: computer.id) } } }
            // Over the picture and not inside its button, so hiding it never connects.
            .overlay(alignment: .topTrailing) {
                if picture != nil {
                    Button(action: blur) {
                        Image(systemName: isBlurred ? "eye.slash.fill" : "eye.fill").font(.body)
                            .frame(width: 44, height: 44).background(.regularMaterial, in: .circle)
                    }
                    .buttonStyle(.plain).hoverEffect(.highlight).padding(8)
                    .accessibilityLabel(isBlurred ? "Show the picture of \(computer.name)" : "Blur the picture of \(computer.name)")
                }
            }
            RowOrStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(computer.name).font(.headline).lineLimit(textSize.isAccessibilitySize ? 3 : 1)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(textSize.isAccessibilitySize ? 3 : 1)
                    if let status {
                        Label(status.rawValue, systemImage: status == .unseen ? "moon.zzz" : status == .helperReady ? "bolt.fill" : "circle.fill")
                            .font(.subheadline).foregroundStyle(status == .unseen ? AnyShapeStyle(.secondary) : AnyShapeStyle(.green))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                if status == .unseen, computer.hardwareAddresses?.isEmpty == false {
                    Button("Wake", action: wake).buttonStyle(.bordered).accessibilityLabel("Wake \(computer.name)")
                }
                Button("Terminal", action: terminal).buttonStyle(.bordered).accessibilityLabel("Terminal on \(computer.name)")
                Button("Details", action: edit).buttonStyle(.bordered).accessibilityLabel("Details for \(computer.name)")
            }
        }
    }

    private var detail: String {
        guard let last = computer.lastUsed else { return computer.host }
        return "Used \(last.formatted(.relative(presentation: .named)))"
    }
}
