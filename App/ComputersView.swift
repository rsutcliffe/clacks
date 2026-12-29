import SwiftUI

struct ComputersView: View {
    let store: ComputerStore
    let discovery: Discovery
    /// A Mac's screen or terminal is over this one, so nothing here needs keeping up to date.
    let isCovered: Bool
    let connect: (Computer) -> Void
    let terminal: (Computer) -> Void
    let files: (Computer) -> Void

    @State private var editing: Computer?
    @State private var showsSettings = false
    @State private var toast: Toast?
    @State private var adding: String?
    @AppStorage("blursPictures") private var blursByDefault = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var probed: [UUID: MacRoute] = [:]

    private var nearby: [Discovery.Found] {
        discovery.found.filter { found in !store.computers.contains { $0.name == found.name } }
    }

    private func route(to computer: Computer) -> MacRoute? {
        let seen = Discovery.status(of: computer, in: discovery.found)
        return seen == .helperReady || seen == .online ? .local : probed[computer.id]
    }

    /// Asks the Macs that Bonjour has not found how they can be reached, all at once.
    private func probe() async {
        await withTaskGroup(of: (UUID, MacRoute?).self) { group in
            for computer in store.computers {
                let seen = Discovery.status(of: computer, in: discovery.found)
                if seen == .helperReady || seen == .online { continue }
                group.addTask { (computer.id, await MacRoute.find(computer)) }
            }
            for await (id, route) in group where !Task.isCancelled { probed[id] = route }
        }
    }

    private var summary: String {
        let routes = store.computers.compactMap(route)
        return [(MacRoute.local, "on this network"), (.mesh, "over Meshnet"), (.unreachable, "not reachable")]
            .compactMap { route, words in
                let count = routes.count { $0 == route }
                return count == 0 ? nil : "\(count) \(words)"
            }.joined(separator: " · ")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 36) {
                    if store.computers.isEmpty { welcome } else {
                        if !summary.isEmpty { Text(summary).font(.subheadline).foregroundStyle(.secondary).padding(.bottom, -20) }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 320, maximum: 460), spacing: 20, alignment: .top)], spacing: 20) {
                            ForEach(store.computers.lastUsedFirst) { computer in
                                Card(computer: computer, picture: store.lastScreen(computer.id), status: Discovery.status(of: computer, in: discovery.found), route: route(to: computer), isBlurred: computer.isBlurred(byDefault: blursByDefault),
                                     connect: { connect(computer) }, edit: { editing = computer }, terminal: { terminal(computer) }, files: { files(computer) }, blur: { toggleBlur(computer) }) {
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
        .task(id: scenePhase == .active && !isCovered) {
            guard scenePhase == .active, !isCovered else { return }
            while !Task.isCancelled {
                // Bonjour is given a moment first, so that a Mac here is not asked for nothing.
                try? await Task.sleep(for: .seconds(1))
                await probe()
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .sheet(item: $editing) { ComputerEditor(store: store, computer: $0) }
        .sheet(isPresented: $showsSettings) { SettingsView(store: store) }
        .toast($toast)
    }

    /// Hiding a picture asks nothing. Showing it again does.
    private func toggleBlur(_ computer: Computer) {
        Task {
            if computer.isBlurred(byDefault: blursByDefault), await !Owner.confirm("Authenticate to unblur \(computer.name)") { return }
            var next = store.computers.first { $0.id == computer.id } ?? computer
            next.toggleBlur(byDefault: blursByDefault)
            do { try store.save(next) } catch { toast = .failure("This change could not be saved: \(error.localizedDescription)") }
        }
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
    let route: MacRoute?
    let isBlurred: Bool
    let connect: () -> Void
    let edit: () -> Void
    let terminal: () -> Void
    let files: () -> Void
    let blur: () -> Void
    let wake: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.supportsMultipleWindows) private var hasWindows
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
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
                    .clipped()
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .hoverEffect(.lift)
            .accessibilityLabel("Connect to \(computer.name)")
            .contextMenu { if hasWindows { Button("Open in New Window", systemImage: "macwindow.badge.plus") { openWindow(value: MacWindow(mac: computer.id)) } } }
            .overlay(alignment: .topLeading) { if let badge { RouteBadge(badge: badge).dynamicTypeSize(...DynamicTypeSize.xxLarge).padding(10).allowsHitTesting(false) } }
            // Over the picture and not inside its button, so hiding it never connects.
            .overlay(alignment: .topTrailing) {
                if picture != nil {
                    Button(action: blur) {
                        // A padlock, as unblurring asks who you are. Drawn smaller than the area that takes the tap.
                        Image(systemName: isBlurred ? "lock.fill" : "lock.open.fill").font(.footnote.weight(.semibold)).dynamicTypeSize(...DynamicTypeSize.xxLarge)
                            .frame(width: 32, height: 32).background(.regularMaterial, in: .circle)
                            .frame(width: 44, height: 44).contentShape(.circle)
                    }
                    .buttonStyle(.plain).hoverEffect(.highlight).padding(4)
                    .accessibilityLabel(isBlurred ? "Show the picture of \(computer.name)" : "Blur the picture of \(computer.name)")
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                // One line each, so that every card is the same height. The largest text sizes may wrap.
                Group {
                    Text(computer.name).font(.title3.weight(.semibold)).minimumScaleFactor(0.85)
                    Label(condition.words, systemImage: condition.symbol).font(.subheadline).foregroundStyle(.secondary)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
                .lineLimit(textSize.isAccessibilitySize ? nil : 1)
                RowOrStack(spacing: 8) {
                    if route == .unreachable || (route == nil && status == .unseen), computer.hardwareAddresses?.isEmpty == false {
                        icon("power", wake).accessibilityLabel("Wake \(computer.name)")
                    }
                    action("Terminal", "terminal", terminal).accessibilityLabel("Terminal on \(computer.name)")
                    action("Files", "doc.text.magnifyingglass", files).accessibilityLabel("Find files on \(computer.name)")
                    icon("info.circle", edit).accessibilityLabel("Details for \(computer.name)")
                }
                .padding(.top, 8)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(.secondarySystemBackground))
        .clipShape(.rect(cornerRadius: 22))
        .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(.primary.opacity(0.08)) }
    }

    private func icon(_ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: symbol).font(.subheadline.weight(.medium)).frame(minWidth: 24, minHeight: 24) }
            .buttonStyle(.bordered).buttonBorderShape(.capsule)
    }

    private func action(_ title: String, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Label(title, systemImage: symbol).font(.subheadline.weight(.medium)).lineLimit(1).frame(maxWidth: .infinity, minHeight: 24) }
            .buttonStyle(.bordered).buttonBorderShape(.capsule)
    }

    private var badge: RouteBadge.Badge? {
        route.map { route in
            let words = CardWords.badge(route, meshName: MacRoute.meshName(of: computer))
            return switch route {
            case .local: .init(words: words, symbol: "wifi", colour: .green)
            case .mesh: .init(words: words, symbol: "globe", colour: .blue)
            case .unreachable: .init(words: words, symbol: "moon.zzz.fill", colour: .gray)
            }
        }
    }

    private var condition: (words: String, symbol: String) {
        CardWords.condition(status: status, route: route, mesh: MacRoute.meshAddresses(of: computer).isEmpty ? nil : MacRoute.meshName(of: computer))
    }

    private var detail: String {
        guard let last = computer.lastUsed else { return computer.host }
        return "Used \(last.formatted(.relative(presentation: .named)))"
    }
}

/// What a card says about reaching its Mac, short enough for one line.
enum CardWords {
    static func badge(_ route: MacRoute, meshName: String) -> String {
        switch route { case .local: "Local"; case .mesh: meshName; case .unreachable: "Offline" }
    }

    /// What the badge does not already say. `mesh` names the other way to it, where there is one.
    static func condition(status: Discovery.Status?, route: MacRoute?, mesh: String?) -> (words: String, symbol: String) {
        let away = route == .mesh ? "" : mesh.map { " · \($0)" } ?? ""
        switch status {
        case .helperReady: return ("Helper ready" + away, "bolt.fill")
        case .online: return ("Screen Sharing" + away, "display")
        default: break
        }
        return switch route {
        case .local: ("Online" + away, "checkmark.circle")
        case .mesh: ("Remote", "checkmark.circle")
        case .unreachable: ("Asleep or off", "powersleep")
        case nil: ("Checking", "ellipsis.circle")
        }
    }
}

/// Icon and words, so that the colour is never the only sign.
private struct RouteBadge: View {
    struct Badge { let words: String, symbol: String, colour: Color }
    let badge: Badge

    var body: some View {
        Label { Text(badge.words) } icon: { Image(systemName: badge.symbol).foregroundStyle(badge.colour) }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.regularMaterial, in: .capsule)
    }
}
