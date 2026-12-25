import FastLink
import GameController
import SwiftUI
import Tunnel

extension Session: Identifiable {}

private extension Color { static let card = Color(red: 0.13, green: 0.14, blue: 0.16) }

struct ViewerView: View {
    @Bindable var session: Session
    let macs: [Computer]
    let open: (Computer) -> Void
    let close: () -> Void
    @State private var keyRowHeight: CGFloat = 0
    @State private var password = ""

    var body: some View {
        ZStack {
            Color(red: 0.055, green: 0.06, blue: 0.075).ignoresSafeArea()
            ScreenHost(view: session.screen).ignoresSafeArea()
                .opacity(session.phase == .live ? 1 : 0.35)
                .allowsHitTesting(session.phase == .live)
                .accessibilityHidden(session.phase != .live)
                .accessibilitySortPriority(-1)
            ExternalDisplayRequest().frame(width: 0, height: 0).accessibilityHidden(true)
            if session.phase == .live {
                if ExternalDisplay.shared.isShowing && !session.showsKeyboard { ShortcutDeck(session: session) }
                if !session.hasPicture {
                    HStack(spacing: 14) { ProgressView(); Text("Waiting for the first picture").font(.headline) }
                        .padding(22).background(Color.card, in: .rect(cornerRadius: 20))
                }
                if session.showsStats { StatsCard(session: session) }
                if let seconds = session.idleSecondsLeft { StillThere(seconds: seconds, stay: session.keepOn) }
                ControlBar(session: session, macs: macs, open: open, close: close).padding(.bottom, keyRowHeight)
                if session.showsKeyboard {
                    KeyRow(session: session)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { keyRowHeight = $0; session.screen.keyRowHeight = $0 }
                        .onDisappear { keyRowHeight = 0; session.screen.keyRowHeight = 0 }
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            } else { StatusCard(session: session, macs: macs, open: open, close: close) }
        }
        .toast($session.toast)
        #if DEBUG
        .overlay(alignment: .topTrailing) { if TestLaunch.isTesting { BarBuildCount() } }
        #endif
        .onAppear { ExternalDisplay.shared.screen = session.screen }
        .onAppear { session.followKeyboard() }
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidConnect)) { _ in session.followKeyboard() }
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidDisconnect)) { _ in session.followKeyboard() }
        .onDisappear { if ExternalDisplay.shared.screen === session.screen { ExternalDisplay.shared.screen = nil } }
        .confirmationDialog("Install Clacks Helper on \(session.computer.name)?", isPresented: $session.asksToInstallHelper, titleVisibility: .visible) {
            Button("Install") { session.installHelper() }
        } message: { Text(HelperSetup.whatHappens) }
        .alert("Password for \(session.computer.name)", isPresented: asking(.password)) {
            SecureField("Mac password", text: $password)
            Button("Cancel", role: .cancel) { password = "" }
            Button("Save and Unlock") { session.savePassword(password); password = "" }
        } message: { Text("Kept in this device's Keychain, and typed only after Face ID, Touch ID or your passcode.") }
        .alert("Is \(session.computer.name) locked?", isPresented: asking(.cannotTell)) {
            Button("Cancel", role: .cancel) {}
            Button("Type Password") { session.unlockMac(evenIfUnsure: true) }
        } message: { Text("Clacks cannot tell. Carry on only if you can see the lock screen, or the password could be typed somewhere else. Updating Clacks Helper on that Mac lets Clacks check.") }
        .environment(\.colorScheme, .dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        #if !os(visionOS)
        .defersSystemGestures(on: .all)
        #endif
    }

    private func asking(_ question: Session.UnlockQuestion) -> Binding<Bool> {
        Binding(get: { session.unlockQuestion == question }, set: { if !$0 && session.unlockQuestion == question { session.unlockQuestion = nil } })
    }
}

private struct ScreenHost: UIViewRepresentable {
    let view: ScreenView
    func makeUIView(context: Context) -> ScreenView { view }
    func updateUIView(_ view: ScreenView, context: Context) {}
}

private struct StillThere: View {
    let seconds: Int
    let stay: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text("Still there?").font(.title3.weight(.bold))
            Text("Disconnecting in \(seconds) seconds because Clacks has not been used.").multilineTextAlignment(.center).monospacedDigit()
            Button("Stay Connected", action: stay).prominent().controlSize(.large)
        }
        .padding(24)
        .frame(maxWidth: 340)
        .background(.regularMaterial, in: .rect(cornerRadius: 20))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: Connection stats

private struct StatsCard: View {
    let session: Session

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 16) {
                Text("Connection").font(.footnote.weight(.semibold))
                Spacer()
                Button { session.showsStats = false } label: { Image(systemName: "xmark").font(.footnote.weight(.bold)).frame(minWidth: 44, minHeight: 32).contentShape(.rect) }
                    .buttonStyle(.plain).hoverEffect(.highlight).accessibilityLabel("Hide connection stats")
            }
            row("Route", session.route.map { $0 == .fast ? "Helper, encrypted" : $0 == .secure ? "Screen Sharing, encrypted" : "Screen Sharing, not encrypted" })
            row("Frames a second", session.figures.framesPerSecond.map(String.init) ?? "0")
            row("Receiving", session.figures.bytesPerSecond.map { "\(Int64($0).formatted(.byteCount(style: .binary)))/s" })
            row("Picture", session.size.width > 0 ? "\(Int(session.size.width)) by \(Int(session.size.height))".replacing(",", with: "") : nil)
            row("Reply time", session.figures.roundTrip.map { "\($0) ms" })
            if session.route == .fast {
                row("Shown a second", session.figures.shownPerSecond.map(String.init))
                row("Skipped a second", session.figures.skippedPerSecond.map(String.init))
                row("Late a second", session.figures.stuttersPerSecond.map(String.init))
                // From the moment the Mac captured the frame, so the Mac's own screen refresh is not in it.
                row("Delay from capture", session.figures.macDelay.flatMap { mac in session.figures.deviceDelay.map { "\(mac + $0) ms" } })
                row("Of it, on this device", session.figures.deviceDelay.map { "\($0) ms" })
            }
        }
        .font(.footnote.monospacedDigit())
        .padding(14)
        .frame(width: 280)
        .background(.regularMaterial, in: .rect(cornerRadius: 16))
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func row(_ name: String, _ value: String?) -> some View {
        HStack { Text(name).foregroundStyle(.secondary); Spacer(); Text(value ?? "Not known") }
            .accessibilityElement(children: .combine)
    }
}

/// A menu that is put together when it is opened, which SwiftUI's own cannot be.
/// The Mac's open apps, each with a picture of its front window. Choosing one brings it forward.
private struct WindowsGrid: View {
    let session: Session
    let close: () -> Void
    @State private var search = ""

    var body: some View {
        VStack(spacing: 0) {
            if session.canLaunch {
                TextField("Search apps on the Mac", text: $search)
                    .textFieldStyle(.roundedBorder).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .padding([.horizontal, .top], 16)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 16)], spacing: 16) {
                        ForEach(open) { app in
                            Button { session.showApp(app.id); close() } label: {
                                VStack(spacing: 6) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 8).fill(.quaternary)
                                        if let picture = session.windowPictures[app.id] { Image(uiImage: picture).resizable().scaledToFit().padding(4) }
                                        else { Image(systemName: "macwindow").font(.largeTitle).foregroundStyle(.secondary) }
                                    }
                                    .frame(height: 120)
                                    Text(app.name).font(.subheadline).lineLimit(1).fontWeight(app.id == session.apps?.current ? .semibold : .regular)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if !installed.isEmpty {
                        Text("All apps").font(.headline)
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(installed) { app in
                                Button { session.launch(app); close() } label: {
                                    Text(app.name).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                                }
                                .buttonStyle(.plain).hoverEffect(.highlight)
                            }
                        }
                    }
                }
                .padding(16)
            }
        }
        .frame(minWidth: 420, idealWidth: 620, minHeight: 300, idealHeight: 460)
        .task { session.askForPictures(); session.askForApplications() }
    }

    private var open: [RunningApps.One] { (session.apps?.all ?? []).filter { matches($0.name) } }
    private var installed: [MacApplication] { session.applications.filter { matches($0.name) } }
    private func matches(_ name: String) -> Bool { search.isEmpty || name.localizedStandardContains(search) }
}

private struct MenusButton: UIViewRepresentable {
    let session: Session

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .custom)
        button.showsMenuAsPrimaryAction = true
        button.preferredMenuElementOrder = .fixed      // the Mac's order, even when the menu opens upwards
        button.accessibilityLabel = "Mac menus"
        button.isPointerInteractionEnabled = true
        button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak session] done in
            done(session.map { MacMenuElements.top($0) } ?? [])
        }])
        return button
    }
    func updateUIView(_ button: UIButton, context: Context) { button.isEnabled = context.environment.isEnabled }
}

// MARK: Control bar

private struct ControlBar: View {
    @Bindable var session: Session
    let macs: [Computer]
    let open: (Computer) -> Void
    let close: () -> Void
    @AppStorage("barEdge") private var savedEdge = ""
    @AppStorage("barPlace") private var place = 0.5
    @State private var drag: CGPoint?
    @State private var showsWindows = false
    @State private var size = CGSize.zero
    /// Tucked away to a small tab, only when the person says so.
    @AppStorage("barTucked") private var isTucked = false
    @AppStorage("barHidden") private var hidden = ""
    private func shows(_ button: BarButton) -> Bool { !BarButton.hidden(hidden).contains(button) }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Side: String { case top, leading, bottom, trailing }

    var body: some View {
        GeometryReader { area in
            let side = Side(rawValue: savedEdge) ?? (area.size.width > area.size.height ? .trailing : .bottom)
            let isVertical = side == .leading || side == .trailing
            bar(isVertical, in: area.size)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
                .position(drag ?? rest(side, area.size))
                .animation(reduceMotion || drag != nil ? nil : .snappy(duration: 0.3), value: savedEdge)
                .animation(reduceMotion || drag != nil ? nil : .snappy(duration: 0.3), value: place)
        }
        .coordinateSpace(.named("viewer"))
    }

    private func rest(_ side: Side, _ area: CGSize) -> CGPoint {
        func along(_ length: CGFloat, _ own: CGFloat) -> CGFloat { min(max(place * length, own / 2), max(length - own / 2, length / 2)) }
        return switch side {
        case .top: CGPoint(x: along(area.width, size.width), y: size.height / 2)
        case .bottom: CGPoint(x: along(area.width, size.width), y: area.height - size.height / 2)
        case .leading: CGPoint(x: size.width / 2, y: along(area.height, size.height))
        case .trailing: CGPoint(x: area.width - size.width / 2, y: along(area.height, size.height))
        }
    }

    private func settle(_ p: CGPoint, _ area: CGSize) {
        let distances: [(Side, CGFloat)] = [(.top, p.y), (.bottom, area.height - p.y), (.leading, p.x), (.trailing, area.width - p.x)]
        let side = distances.min { $0.1 < $1.1 }!.0
        savedEdge = side.rawValue
        place = side == .top || side == .bottom ? p.x / area.width : p.y / area.height
        drag = nil
    }

    private func bar(_ isVertical: Bool, in area: CGSize) -> some View {
        #if DEBUG
        let _ = { TestLaunch.barBuilds += 1 }()
        #endif
        let layout = isVertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        if isTucked {
            return AnyView(Button { isTucked = false } label: {
                Image(systemName: "slider.horizontal.3").font(.system(size: 18, weight: .medium)).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain).hoverEffect(.highlight)
            .barGlass(in: .capsule)
            .padding(8)
            .accessibilityLabel("Show the control bar"))
        }
        return AnyView(ViewThatFits(in: isVertical ? .vertical : .horizontal) {
            layout { grip(isVertical, area); nameItem; controls; tuckItem; closeItem }
            layout { grip(isVertical, area); nameItem; ScrollView(isVertical ? .vertical : .horizontal) { layout { controls } }.scrollIndicators(.hidden); tuckItem; closeItem }
        }
        .padding(6)
        .fixedSize(horizontal: isVertical, vertical: !isVertical)
        .barGlass(in: .rect(cornerRadius: 26))
        .padding(8)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge))
    }

    private func grip(_ isVertical: Bool, _ area: CGSize) -> some View {
        Capsule().fill(.secondary).frame(width: isVertical ? 28 : 5, height: isVertical ? 5 : 28)
            .frame(width: isVertical ? 64 : 28, height: isVertical ? 28 : 52)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("viewer")).onChanged { drag = $0.location }.onEnded { settle($0.location, area) })
            .accessibilityLabel("Move the control bar")
            .accessibilityAction(named: "Move to the top") { savedEdge = Side.top.rawValue }
            .accessibilityAction(named: "Move to the bottom") { savedEdge = Side.bottom.rawValue }
            .accessibilityAction(named: "Move to the left") { savedEdge = Side.leading.rawValue }
            .accessibilityAction(named: "Move to the right") { savedEdge = Side.trailing.rawValue }
    }

    @ViewBuilder private var controls: some View {
        if shows(.screen), let displays = session.displays, let next = displays.next, displays.all.count > 1 {
            item("Screen\n\(displays.position) of \(displays.all.count)", BarButton.screen.symbol) { session.showScreen(next.id) }
                .accessibilityHint("Shows \(next.name) instead")
        }
        if shows(.menus), session.menuBar != nil {
            face("Menus", BarButton.menus.symbol).contentShape(.rect)
                .accessibilityHidden(true)
                .overlay { MenusButton(session: session) }
                .opacity(session.isViewOnly ? 0.4 : 1).disabled(session.isViewOnly)
        }
        if shows(.windows), session.takesPictures, session.apps != nil {
            item("Windows", BarButton.windows.symbol) { showsWindows = true }
                .accessibilityHint("Shows the Mac's open apps with a picture of each")
                .popover(isPresented: $showsWindows) { WindowsGrid(session: session, close: { showsWindows = false }) }
        }
        if shows(.keys) || session.showsKeyboard { item("Keys", BarButton.keys.symbol, on: session.showsKeyboard) { session.showsKeyboard.toggle() }.disabled(session.isViewOnly) }
        if shows(.pointer) {
            item(session.usesTrackpad ? "Trackpad" : "Touch", session.usesTrackpad ? "rectangle.and.hand.point.up.left" : "hand.tap") { session.togglePointer() }
                .accessibilityHint("Switches between tapping the screen and moving the pointer like a trackpad")
        }
        if shows(.lookOnly) || session.isViewOnly { item("Look only", session.isViewOnly ? "eye.fill" : "eye", on: session.isViewOnly) { session.isViewOnly.toggle() } }
        if shows(.zoom) { item(session.isZoomed ? "Fit" : "Zoom", session.isZoomed ? "arrow.down.right.and.arrow.up.left" : "plus.magnifyingglass") {
            if session.isZoomed { session.screen.showAll() } else { session.screen.zoom(by: 2) }
        } }
        if shows(.unlockMac), session.route == .fast || session.route == .secure {
            item("Unlock Mac", BarButton.unlockMac.symbol, on: session.macIsLocked == true) { session.unlockMac() }.disabled(session.isViewOnly)
                .accessibilityHint("Types your password on the Mac's lock screen after Face ID")
        }
        AppsMenu(session: session).equatable()
        if shows(.screenSize) { SizeMenu(session: session).equatable() }
        if shows(.paste) {
            item(session.route == .open ? "Type" : "Paste", BarButton.paste.symbol) { session.pasteToMac() }.disabled(session.isViewOnly)
                .accessibilityHint(session.route == .open ? "Types this device's clipboard on the Mac" : "Pastes this device's clipboard on the Mac")
        }
        if shows(.copy), session.route != .open { item("Copy", BarButton.copy.symbol) { Task { await session.copyFromMac() } }.accessibilityHint("Copies the Mac's clipboard to this device") }
        if let canSpeak = session.canSpeak, shows(.microphone) || session.isSpeaking {
            item(canSpeak ? (session.isSpeaking ? "Mic on" : "Mic off") : "Set up\non Mac", canSpeak && session.isSpeaking ? "mic.fill" : "mic.slash", on: session.isSpeaking) { session.toggleMic() }
                .disabled(!canSpeak)
                .accessibilityLabel(canSpeak ? "Microphone" : "Microphone, install it from Clacks Helper on the Mac")
                .accessibilityHint("Lets apps on the Mac hear you")
        }
        // Shown while recording even if hidden by choice, so it can always be stopped.
        if session.route == .fast, shows(.record) || session.isRecording {
            item(session.isRecording ? "Stop recording" : "Record", session.isRecording ? "stop.circle.fill" : "record.circle", on: session.isRecording) { session.toggleRecording() }
                .accessibilityHint("Saves the Mac's screen to Files")
        }
        if !shows(.sound) {
        } else if session.route == .fast && session.canSound {
            item(session.usesSound ? "Sound" : "Muted", session.usesSound ? "speaker.wave.2" : "speaker.slash") { session.usesSound.toggle() }
                .accessibilityHint("Plays the Mac's sound on this device")
        } else if session.route != nil {
            item(session.route == .fast ? "Update\nhelper" : "Needs\nhelper", "speaker.slash") {}.disabled(true)
                .accessibilityLabel(session.route == .fast ? "Sound, update the helper on this Mac to use it" : "Sound, needs the Clacks Helper")
        }
        if shows(.lessData), session.route != .fast {
            item("Less data", BarButton.lessData.symbol, on: session.usesReducedColour) { session.usesReducedColour.toggle() }.accessibilityHint("Uses fewer colours, for a slow connection")
        }
        if let route = session.route {
            face(nil, route == .fast ? "bolt.fill" : route == .secure ? "lock.fill" : "lock.open.fill")
                .foregroundStyle(route == .open ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary.opacity(0.75)))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(route == .fast ? "Connected through the Mac helper, encrypted" : route == .secure ? "Connected through Screen Sharing, encrypted" : "Connected through Screen Sharing, not encrypted")
        }
    }

    /// Which Mac this is. Never scrolls out of sight.
    private var nameItem: some View {
        MacMenu(current: session.computer, macs: macs, stats: $session.showsStats, open: open) {
            face(session.computer.name.onTwoLines, "desktopcomputer").contentShape(.rect)
        }
        .buttonStyle(.plain).hoverEffect(.highlight)
        .accessibilityLabel(macs.count > 1 ? "\(session.computer.name), switch to another Mac" : session.computer.name)
    }

    @ViewBuilder private var tuckItem: some View {
        if shows(.hide) { item("Hide bar", BarButton.hide.symbol) { isTucked = true } }
    }

    /// Never scrolls out of sight.
    private var closeItem: some View { item("Close", "xmark", action: close) }

    private func item(_ title: String, _ symbol: String, on: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            face(nil, symbol)
                .foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .background(on ? AnyShapeStyle(Color.coral) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 16))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(title.replacing("\n", with: " "))
        .help(title.replacing("\n", with: " "))
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The bar's menus are views of their own: a menu rebuilt while it is open jumps back to the top,
/// so only what a menu shows may redraw it.
private struct AppsMenu: View, Equatable {
    let session: Session
    nonisolated static func == (a: Self, b: Self) -> Bool { a.session === b.session }
    @AppStorage("ownShortcuts") private var ownShortcuts = ""

    var body: some View {
        #if DEBUG
        let _ = { TestLaunch.barBuilds += 1 }()
        #endif
        return Menu {
            if let apps = session.apps {
                Picker("Open on the Mac", selection: Binding(get: { apps.current }, set: { session.showApp($0) })) {
                    ForEach(apps.all) { Text($0.name).tag($0.id) }
                }.pickerStyle(.inline)
                Toggle("Show only this app's window", systemImage: "macwindow", isOn: Binding(get: { session.windowApp != 0 }, set: { session.showWindow(app: $0 ? apps.current : 0) }))
            } else {
                Text(session.route == .fast ? "Update the helper on this Mac to list its apps" : "The list of apps needs the Clacks Helper")
            }
            if session.takesPrecise {
                Button("Lock the mouse, for games and 3D", systemImage: "computermouse") {
                    if GameMouse.isPlugged { GameMouse.show(over: session.screen) } else { session.toast = .failure("Connect a mouse or trackpad to this device first.") }
                }
            }
            Toggle("Game controller as keys and mouse", systemImage: "gamecontroller", isOn: Binding(get: { session.padIsOn }, set: { _ in session.togglePad() }))
            Menu("Choose buttons", systemImage: "slider.horizontal.3") { ButtonChooser() }
                .menuActionDismissBehavior(.disabled)
            Section("Mac shortcuts") {
                Button("Spotlight", systemImage: "magnifyingglass") { session.screen.tapKey(0x2C, .command) }
                Button("Mission Control", systemImage: "rectangle.3.group") { session.screen.tapKey(0x52, .control) }
                Button("This app's windows", systemImage: "macwindow.on.rectangle") { session.screen.tapKey(0x51, .control) }
                Button("Desktop to the left", systemImage: "arrow.left") { session.screen.tapKey(0x50, .control) }
                Button("Desktop to the right", systemImage: "arrow.right") { session.screen.tapKey(0x4F, .control) }
                ForEach(OwnShortcut.load(ownShortcuts).map(\.shortcut)) { one in
                    Button(one.title, systemImage: one.symbol) { session.screen.tapKey(one.hid, one.modifiers, character: one.character) }
                }
            }
        } label: { face(nil, "square.grid.2x2").contentShape(.rect) }
            .menuOrder(.fixed)
            .buttonStyle(.plain).hoverEffect(.highlight)
            .disabled(session.isViewOnly)
            .accessibilityLabel("Apps")
    }
}

private struct SizeMenu: View, Equatable {
    let session: Session
    nonisolated static func == (a: Self, b: Self) -> Bool { a.session === b.session }

    var body: some View {
        #if DEBUG
        let _ = { TestLaunch.barBuilds += 1 }()
        #endif
        return Menu {
            if let cover = session.coveredBy {
                Text("\(cover) is filling this Mac's screen. Quit it on the Mac to change the size.")
            } else if let sizes = session.sizes {
                let best = session.bestSize, rest = sizes.choices.filter { $0 != best && $0 != sizes.own }
                Picker("Screen size", selection: Binding(get: { sizes.now }, set: { session.choose($0) })) {
                    if let best, best != sizes.own { Text("Best for this \(UIDevice.current.model), \(name(best))").tag(best) }
                    Text("The Mac's own size, \(name(sizes.own))").tag(sizes.own)
                    ForEach(rest, id: \.self) { Text(name($0)).tag($0) }
                }.pickerStyle(.inline)
            } else {
                Text(session.route == .open ? "Needs the secure tunnel or the Clacks Helper" : session.sizesProblem ?? "Asking the Mac which sizes it has")
            }
        } label: { face(nil, session.isChangingSize ? "hourglass" : "textformat.size").contentShape(.rect) }
            .menuOrder(.fixed)
            .buttonStyle(.plain).hoverEffect(.highlight)
            .disabled(session.isChangingSize)
            .accessibilityLabel("Screen size")
            .accessibilityHint("Makes everything on the Mac larger or smaller while you are connected")
    }
    private func name(_ s: ScreenSize) -> String { "\(s.width) by \(s.height)".replacing(",", with: "") }
}

/// A button on the control bar.
@MainActor private func face(_ title: String?, _ symbol: String) -> some View {
    VStack(spacing: 3) {
        Image(systemName: symbol).font(.system(size: 18, weight: .medium)).frame(height: 22)
        if let title { Text(title).font(.caption2.weight(.medium)).lineLimit(3).multilineTextAlignment(.center) }
    }
    .frame(minWidth: 48, minHeight: 48)
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: 76)
}

/// The saved Macs, the last used first, with this one ticked.
private struct MacMenu<Face: View>: View {
    let current: Computer
    let macs: [Computer]
    var stats: Binding<Bool>?
    let open: (Computer) -> Void
    @ViewBuilder let face: Face

    var body: some View {
        Menu {
            Picker("Switch to", selection: Binding(get: { current.id }, set: { id in if id != current.id, let next = macs.first(where: { $0.id == id }) { open(next) } })) {
                ForEach(macs.sorted { ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) }) { Text($0.name).tag($0.id) }
            }.pickerStyle(.inline)
            if let stats { Toggle("Connection stats", systemImage: "chart.xyaxis.line", isOn: stats) }
        } label: { face }.menuOrder(.fixed)
    }
}

// MARK: Keys

private struct KeyRow: View {
    let session: Session

    var body: some View {
        HStack(spacing: 0) {
            Button { session.showsKeyboard = false } label: { cap { Image(systemName: "keyboard.chevron.compact.down").font(.callout.weight(.medium)) } }
                .buttonStyle(.plain).accessibilityLabel("Hide the keys").padding(.leading, 14).padding(.vertical, 8)
            keys
        }
        .background(.regularMaterial)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private var keys: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                key("esc", "Escape", 0x29)
                key("tab", "Tab", 0x2B)
                modifier("control", "Control", .control)
                modifier("option", "Option", .option)
                modifier("command", "Command", .command)
                modifier("shift", "Shift", .shift)
                gap
                symbol("arrow.left", "Left", 0x50); symbol("arrow.down", "Down", 0x51); symbol("arrow.up", "Up", 0x52); symbol("arrow.right", "Right", 0x4F)
                gap
                // iPadOS keeps these for itself, so they need buttons here.
                key("Spotlight", "Spotlight", 0x2C, .command)
                key("Next app", "Next app", 0x2B, .command)
                key("Mission Control", "Mission Control", 0x52, .control)
                gap
                symbol("delete.right", "Forward delete", 0x4C)
                key("home", "Home", 0x4A); key("end", "End", 0x4D); key("page up", "Page up", 0x4B); key("page down", "Page down", 0x4E)
                gap
                ForEach(1...12, id: \.self) { n in key("F\(n)", "F\(n)", 0x39 + n) }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
        }
        .scrollIndicators(.hidden)
    }

    private var gap: some View { Color.clear.frame(width: 8, height: 1) }

    private func key(_ title: String, _ name: String, _ hid: Int, _ extra: KeyModifiers = []) -> some View {
        Button { session.screen.tapKey(hid, extra) } label: { cap { Text(title).font(.callout.weight(.medium)) } }.buttonStyle(.plain).accessibilityLabel(name)
    }
    private func symbol(_ symbol: String, _ name: String, _ hid: Int) -> some View {
        Button { session.screen.tapKey(hid) } label: { cap { Image(systemName: symbol).font(.callout.weight(.medium)) } }
            .buttonStyle(.plain).buttonRepeatBehavior(.enabled).accessibilityLabel(name)
    }

    /// Tap for the next key only, tap again to keep it down, tap once more to let go.
    private func modifier(_ symbol: String, _ name: String, _ m: KeyModifiers) -> some View {
        let hold = session.modifiers[m]
        return Button { session.cycle(m) } label: {
            cap(on: hold != nil) { HStack(spacing: 5) { Image(systemName: symbol); if hold == .locked { Image(systemName: "lock.fill").font(.caption2) } }.font(.callout.weight(.medium)) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityValue(hold == .locked ? "Held down" : hold == .once ? "On for the next key" : "Off")
    }

    private func cap(on: Bool = false, @ViewBuilder _ label: () -> some View) -> some View {
        label().padding(.horizontal, 13).frame(minWidth: 46, minHeight: 44)
            .foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background(on ? AnyShapeStyle(Color.coral) : AnyShapeStyle(.primary.opacity(0.1)), in: .rect(cornerRadius: 10))
            .contentShape(.rect)
    }
}

// MARK: When it is not connected

private struct StatusCard: View {
    let session: Session
    let macs: [Computer]
    let open: (Computer) -> Void
    let close: () -> Void
    @State private var username = ""
    @State private var password = ""
    @State private var showsFingerprint = false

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
            title("The Mac ended the connection")
            detail("Someone chose Disconnect there, or another device connected.")
            buttons("Connect Again") { session.start() }
        case .unencrypted:
            title("The Mac helper is not reachable")
            detail("Clacks can use Screen Sharing instead, but the secure tunnel is off for this Mac. Others on the network could see your screen and what you type.")
            buttons("Try Again") { session.start() }
            Button("Connect Without Encryption") { session.connectUnencrypted() }.buttonStyle(.bordered).controlSize(.large)
        case .trust(let identity, false, let jump):
            title(jump ? "Is this your jump host?" : "Is this your Mac?")
            detail("This is the first secure connection \(jump ? "through \(session.computer.jump?.host ?? "the jump host")" : "to \(session.computer.name)").")
            if showsFingerprint {
                detail("Its fingerprint is:")
                code(identity.fingerprint)
                detail("To be certain, run this on \(jump ? "the jump host" : "the Mac") and check that it shows the same:")
                code("ssh-keygen -lf /etc/ssh/ssh_host_\(kind(identity))_key.pub")
            } else {
                Button("Check Fingerprint") { showsFingerprint = true }.buttonStyle(.bordered).controlSize(.large)
            }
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
    private func kind(_ identity: HostIdentity) -> String { identity.publicKey.hasPrefix("ssh-ed25519") ? "ed25519" : "ecdsa" }
    private func code(_ text: String) -> some View {
        // One line: wrapping would add a hyphen that is not part of it.
        Text(text).font(.callout.monospaced()).lineLimit(1).minimumScaleFactor(0.5).textSelection(.enabled).padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.07), in: .rect(cornerRadius: 12))
    }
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

extension String {
    /// Broken at the space nearest the middle, because the control bar is measured before text wraps.
    var onTwoLines: String {
        let words = split(separator: " ")
        guard count > 9, words.count > 1 else { return self }
        let breaks = (1..<words.count).map { (words[..<$0].joined(separator: " "), words[$0...].joined(separator: " ")) }
        let best = breaks.min { max($0.0.count, $0.1.count) < max($1.0.count, $1.1.count) }!
        return best.0 + "\n" + best.1
    }
}

private extension View {
    /// The control bar's glass. Vision Pro has its own kind.
    func barGlass(in shape: some InsettableShape) -> some View {
        #if os(visionOS)
        glassBackgroundEffect(in: shape)
        #else
        glassEffect(.regular.tint(.black.opacity(0.45)), in: shape)
        #endif
    }
}

#if DEBUG
/// Read by the UI test. It redraws only itself.
private struct BarBuildCount: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            Text("\(TestLaunch.barBuilds)").font(.caption2).opacity(0.02).allowsHitTesting(false).accessibilityIdentifier("barBuilds")
        }
    }
}
#endif
