import FastLink
import RFB
import UIKit

/// The Mac's screen under the person's fingers: picture, pointer, touch, mouse and keyboard.
final class ScreenView: UIView, UIKeyInput, UIGestureRecognizerDelegate, UIPointerInteractionDelegate {
    /// Nothing reaches the Mac through this while Clacks is covered.
    var remote: (any Remote)? { get { isBlocked ? nil : connected } set { connected = newValue } }
    private var connected: (any Remote)?
    /// Set while the app's lock or privacy cover is up. A hardware keyboard would otherwise type behind it.
    var isBlocked = false {
        willSet { if newValue, !isBlocked { releaseEverything() } }
        didSet {
            guard isBlocked != oldValue else { return }
            if isBlocked { _ = resignFirstResponder() } else if window != nil { becomeFirstResponder() }
        }
    }
    /// Set while the terminal is over the screen, which then has the keyboard. Using it still counts as use.
    var isAside = false {
        didSet {
            guard isAside != oldValue else { return }
            if isAside { _ = resignFirstResponder() } else if window != nil { becomeFirstResponder() }
        }
    }
    /// When the person last did anything, for disconnecting an unattended device.
    var lastUse = Date.now
    private func used() { if !isBlocked { lastUse = .now } }
    private lazy var touchWatcher = TouchWatcher { [weak self] in self?.used() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // On the window, so that the control bar and the key row count as use too.
        touchWatcher.view?.removeGestureRecognizer(touchWatcher)
        window?.addGestureRecognizer(touchWatcher)
    }

    /// Control-Command-Q. Sent even when covered or in Look only: it can only make the Mac safer.
    func lockMac() {
        let q = KeyPress(hid: 0x14, characters: "q", plain: "q", modifiers: [.control, .command])
        connected?.releaseAll()
        connected?.key(q, down: true, isRepeat: false)
        connected?.key(q, down: false, isRepeat: false)
    }
    var usesTrackpad = false { didSet { resetGestures() } }
    /// A monitor's view, while the picture is shown there and this one is the trackpad.
    var away: UIView? {
        didSet {
            guard away !== oldValue else { return }
            let host = away ?? self
            if let picture { host.insertSubview(picture, at: 0) }
            host.layer.addSublayer(pointerLayer)
            resetGestures()
            updateInset()
            layoutPicture()
        }
    }
    private var isTrackpad: Bool { usesTrackpad || away != nil }
    var isViewOnly = false { didSet { if isViewOnly { releaseEverything() } } }
    var stickyModifiers: () -> KeyModifiers = { [] }
    var usedStickyModifiers: () -> Void = {}
    /// Return true to take over a key, such as Command-V, which has to bring the clipboard along first.
    var intercept: (KeyPress) -> Bool = { _ in false }
    var onViewport: (Viewport) -> Void = { _ in }
    var onActivity: () -> Void = {}
    /// Files dragged on to the Mac's screen from another app.
    var onFiles: ([URL]) -> Void = { _ in }
    /// Pixels for each point on the Mac's display, once it has said. Until then, a guess from the number of pixels.
    var pixelsPerPoint: CGFloat?

    private(set) var viewport = Viewport() { didSet { if viewport != oldValue { place(); onViewport(viewport) } } }
    let picture = PictureView.make()
    private(set) var showsVideo = false
    private let pointerLayer = CALayer()
    private var pointer = CGPoint(x: 0.5, y: 0.5), pointerSize = CGSize.zero, pointerTip = CGPoint.zero
    private var pointerVisible = true, hasMacPointer = false
    private var lastLocalMove = Date.distantPast

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(red: 0.055, green: 0.06, blue: 0.075, alpha: 1)
        clipsToBounds = true
        isMultipleTouchEnabled = true
        if let picture { addSubview(picture) }
        layer.addSublayer(pointerLayer)
        setPointer(image: Self.arrow, size: CGSize(width: 34, height: 50), tip: CGPoint(x: 3, y: 3))
        hasMacPointer = false
        addGestures()
        addInteraction(UIPointerInteraction(delegate: self))
        #if !os(visionOS)
        addInteraction(UIPencilInteraction(delegate: self))        // also keeps the system's undo palette off the Mac's screen
        #endif
        addInteraction(UIDropInteraction(delegate: self))
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardMoved), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        isAccessibilityElement = true
        accessibilityLabel = "Mac screen"
        accessibilityTraits = .allowsDirectInteraction
    }
    required init?(coder: NSCoder) { nil }

    // MARK: Picture and pointer

    func showContent(_ size: CGSize, isVideo: Bool) {
        showsVideo = isVideo
        viewport.content = size
        place()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutPicture()
    }

    func layoutPicture() {
        let size = (away ?? self).bounds
        picture?.frame = size
        viewport.bounds = size.size
        place()
    }

    private func place() {
        picture?.viewport = viewport
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        placePointer()
        CATransaction.commit()
    }

    private func placePointer() {
        pointerLayer.isHidden = !pointerVisible || !viewport.isUsable || isViewOnly && !hasMacPointer
        // Never smaller than a pointer that can be found on a small screen.
        let scale = max(viewport.scale, 15 / max(pointerSize.height, 1)), p = viewport.point(for: pointer)
        pointerLayer.frame = CGRect(x: p.x - pointerTip.x * scale, y: p.y - pointerTip.y * scale, width: pointerSize.width * scale, height: pointerSize.height * scale)
    }

    private func setPointer(image: CGImage?, size: CGSize, tip: CGPoint) {
        pointerSize = size; pointerTip = tip
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pointerLayer.contents = image
        placePointer()
        CATransaction.commit()
    }

    /// The Mac's pointer shape. `nil` means the Mac hides it.
    func macPointer(_ image: CGImage?, size: CGSize, tip: CGPoint) {
        hasMacPointer = true
        setPointer(image: image, size: size, tip: tip)
    }

    /// The Mac's own idea of where the pointer is. While the person is moving it here, here is right.
    func macMovedPointer(to p: CGPoint, visible: Bool) {
        guard Date.now.timeIntervalSince(lastLocalMove) > 0.25 else { return }
        pointerVisible = visible
        if visible { pointer = p }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        placePointer()
        CATransaction.commit()
    }

    private func movePointer(to p: CGPoint, follow: Bool = false) {
        drawPointer(at: p, follow: follow)
        if !isViewOnly { remote?.move(to: p) }
        onActivity()
    }

    private func drawPointer(at p: CGPoint, follow: Bool = false) {
        lastLocalMove = .now
        pointer = p
        pointerVisible = true
        if follow { viewport.reveal(p) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        placePointer()
        CATransaction.commit()
    }

    // MARK: Pencil

    private var takesPen: Bool { !isViewOnly && remote?.takesPrecise == true }

    /// To a helper that knows about pencils, the tip is a tablet's pen. Otherwise it is a mouse, through the gestures.
    private func pen(_ touches: Set<UITouch>, _ phase: PenPhase) {
        guard takesPen, let touch = touches.first(where: { $0.type == .pencil }) else { return }
        let p = viewport.unit(at: touch.location(in: self))
        drawPointer(at: p)
        let lean = cos(touch.altitudeAngle), round = touch.azimuthAngle(in: self)
        // A pencil with no pressure sensor reports none: it presses evenly.
        let pressure = touch.maximumPossibleForce > 0 && touch.force > 0 ? touch.force / touch.maximumPossibleForce : 0.5
        remote?.pen(phase, at: p, pressure: phase == .up ? 0 : pressure, tilt: CGVector(dx: cos(round) * lean, dy: -sin(round) * lean), clicks: max(touch.tapCount, 1))
        if phase == .up { remote?.pen(.away, at: p, pressure: 0, tilt: .zero, clicks: 1) }
        onActivity()
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool { !(touch.type == .pencil && takesPen) }

    /// A squeeze is a right-click: where the pencil is held above the glass, or else where the pointer is.
    func squeezed(at place: CGPoint?) {
        guard !dragging else { return }
        if let place { movePointer(to: viewport.unit(at: place)) }
        press(.right, true)
        press(.right, false)
        onActivity()
    }

    // MARK: Game controller

    func padKey(_ hid: Int, _ character: String, down: Bool) {
        used()
        guard !isViewOnly else { return }
        remote?.key(KeyPress(hid: hid, characters: character, plain: character), down: down, isRepeat: false)
    }

    /// Movements where the helper takes them; otherwise the pointer is pushed along, as by a finger on a trackpad.
    func padMove(dx: CGFloat, dy: CGFloat) {
        used()
        guard !isViewOnly else { return }
        if remote?.takesPrecise == true { remote?.nudge(dx: dx, dy: dy); onActivity() } else { nudge(by: CGPoint(x: dx, y: dy), speed: 0) }
    }

    func padButton(_ button: PointerButton, down: Bool) {
        used()
        if remote?.takesPrecise == true { pressMac(button, down: down) } else { press(button, down) }
    }

    // MARK: Locked mouse

    func nudgeMac(dx: CGFloat, dy: CGFloat) { used(); if !isViewOnly { remote?.nudge(dx: dx, dy: dy) } }
    func pressMac(_ button: PointerButton, down: Bool) { used(); if !isViewOnly { remote?.press(button, down: down) } }
    func wheel(dx: CGFloat, dy: CGFloat) { used(); if !isViewOnly { send(scroll: CGPoint(x: dx, y: dy)) } }

    private func press(_ button: PointerButton, _ down: Bool, clicks: Int = 1) {
        guard !isViewOnly else { return }
        lastLocalMove = .now
        remote?.button(button, down: down, clicks: clicks, at: pointer)
        if !down { usedStickyModifiers() }
    }

    func showAll() { viewport.showAll() }
    /// For the box being typed in, when the person has asked for that.
    func follow(_ area: CGRect) {
        guard UserDefaults.standard.bool(forKey: "followTyping") else { return }
        viewport.follow(area)
    }
    func zoom(by factor: CGFloat) { viewport.zoom(by: factor, around: viewport.isZoomed ? CGPoint(x: bounds.midX, y: bounds.midY) : viewport.point(for: pointer)) }

    func releaseEverything() {
        stopRepeating()
        stopGliding()
        pressed = []
        mouseButtons = []
        dragging = false
        remote?.releaseAll()
    }

    // MARK: Touch

    private lazy var tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
    private lazy var twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(twoFingerTapped))
    private lazy var hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
    private lazy var slide = UIPanGestureRecognizer(target: self, action: #selector(slid))
    private lazy var twoFingerSlide = UIPanGestureRecognizer(target: self, action: #selector(twoFingerSlid))
    private lazy var pencil = UIPanGestureRecognizer(target: self, action: #selector(pencilDragged))
    private lazy var pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
    private lazy var wheel = UIPanGestureRecognizer(target: self, action: #selector(wheelTurned))
    private lazy var hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered))
    private lazy var trackpadPinch = UIPinchGestureRecognizer(target: self, action: #selector(trackpadPinched))
    private lazy var spaceSwipes = [UISwipeGestureRecognizer.Direction.left, .right, .up, .down].map { direction in
        let g = UISwipeGestureRecognizer(target: self, action: #selector(threeFingersSwiped))
        g.numberOfTouchesRequired = 3
        g.direction = direction
        return g
    }
    private var dragging = false
    private var holdFrom = CGPoint.zero
    private var pinchCentre = CGPoint.zero
    private var lastTap = (time: Date.distantPast, place: CGPoint.zero, count: 0)

    private func addGestures() {
        let finger = [NSNumber(value: UITouch.TouchType.direct.rawValue)], pen = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        twoFingerTap.numberOfTouchesRequired = 2
        hold.minimumPressDuration = 0.35
        slide.maximumNumberOfTouches = 1
        twoFingerSlide.minimumNumberOfTouches = 2
        twoFingerSlide.maximumNumberOfTouches = 2
        wheel.allowedScrollTypesMask = .all
        for g in [twoFingerTap, hold, slide, twoFingerSlide] { g.allowedTouchTypes = finger }
        tap.allowedTouchTypes = finger + pen
        pencil.allowedTouchTypes = pen
        wheel.allowedTouchTypes = []                       // scrolling devices only
        trackpadPinch.allowedTouchTypes = []               // and pinching devices only
        for g in spaceSwipes { g.allowedTouchTypes = finger }
        for g in [tap, twoFingerTap, hold, slide, twoFingerSlide, pencil, pinch, trackpadPinch, wheel, hover] + spaceSwipes as [UIGestureRecognizer] {
            g.delegate = self
            g.cancelsTouchesInView = false
            addGestureRecognizer(g)
        }
    }

    private func resetGestures() {
        if dragging { dragging = false; press(.left, false) }
        for g in gestureRecognizers ?? [] { g.isEnabled = false; g.isEnabled = true }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        Set([g, other]) == Set([pinch, twoFingerSlide]) || g === hover || other === hover
    }

    /// Fingers on the glass zoom this picture. A pinch on a trackpad goes to the app on the Mac.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive event: UIEvent) -> Bool {
        if g === pinch { return event.type != .transform }
        if g === trackpadPinch { return event.type == .transform }
        return true
    }

    private var magnified: CGFloat = 1
    @objc private func trackpadPinched(_ g: UIPinchGestureRecognizer) {
        used()
        if g.state == .began { magnified = 1 }
        magnify(by: g.scale)
        g.scale = 1
    }

    /// The Mac takes no pinch from another program, so each fifth of a pinch is one Command-Plus or Command-Minus.
    func magnify(by factor: CGFloat) {
        guard !isViewOnly else { return }
        magnified *= factor
        while magnified >= 1.2 { magnified /= 1.2; remote?.type("=", modifiers: .command); onActivity() }
        while magnified <= 1 / 1.2 { magnified *= 1.2; remote?.type("-", modifiers: .command); onActivity() }
    }

    @objc private func threeFingersSwiped(_ g: UISwipeGestureRecognizer) { swiped(g.direction) }

    /// As on a Mac's trackpad: fingers left shows the space to the right, up shows Mission Control, down the app's windows.
    func swiped(_ direction: UISwipeGestureRecognizer.Direction) {
        let arrow = switch direction { case .left: 0x4F; case .right: 0x50; case .up: 0x52; default: 0x51 }
        tapKey(arrow, .control)
        onActivity()
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        becomeFirstResponder()
        if touchStoppedGlide { return }                     // it was to stop the page, not to click
        let place = g.location(in: self)
        // Counting taps here, not waiting for a double tap, lets a single click go out at once.
        let again = Date.now.timeIntervalSince(lastTap.time) < 0.4 && hypot(place.x - lastTap.place.x, place.y - lastTap.place.y) < 30
        let count = again ? lastTap.count + 1 : 1
        if !isTrackpad { movePointer(to: again ? pointer : viewport.unit(at: place)) }      // a double click must land on one spot
        lastTap = (.now, place, count)
        press(.left, true, clicks: count)
        press(.left, false, clicks: count)
    }

    @objc private func twoFingerTapped(_ g: UITapGestureRecognizer) {
        becomeFirstResponder()
        if !isTrackpad { movePointer(to: viewport.unit(at: g.location(in: self))) }
        press(.right, true)
        press(.right, false)
    }

    @objc private func held(_ g: UILongPressGestureRecognizer) {
        let place = g.location(in: self)
        switch g.state {
        case .began:
            becomeFirstResponder()
            if !isTrackpad { movePointer(to: viewport.unit(at: place)) }
            holdFrom = place
            dragging = true
            press(.left, true)
            #if !os(visionOS)                  // nothing in a headset to tap back with
            UIImpactFeedbackGenerator(style: .medium, view: self).impactOccurred(at: place)
            #endif
        case .changed:
            guard dragging else { return }
            if isTrackpad { nudge(by: CGPoint(x: place.x - holdFrom.x, y: place.y - holdFrom.y), speed: 0); holdFrom = place } else { movePointer(to: viewport.unit(at: place), follow: true) }
        case .ended, .cancelled, .failed:
            guard dragging else { return }
            dragging = false
            press(.left, false)
        default: break
        }
    }

    @objc private func slid(_ g: UIPanGestureRecognizer) {
        let d = g.translation(in: self), v = g.velocity(in: self)
        g.setTranslation(.zero, in: self)
        guard g.state == .changed || g.state == .ended else { return }
        if isTrackpad { nudge(by: d, speed: hypot(v.x, v.y)) } else if viewport.isZoomed { viewport.pan(by: d) } else {
            scroll(d, at: g.location(in: self))
            if g.state == .ended { glide(v) }
        }
    }

    /// Moves the pointer like a trackpad does: slow for precision, faster the quicker the finger goes.
    private func nudge(by d: CGPoint, speed: CGFloat) {
        let gain = (1 + min(speed / 700, 2.5)) / max(viewport.scale, 0.01) * (viewport.isZoomed ? viewport.zoom.squareRoot() : 1)
        guard viewport.isUsable else { return }
        movePointer(to: CGPoint(x: min(max(pointer.x + d.x * gain / viewport.content.width, 0), 1),
                                y: min(max(pointer.y + d.y * gain / viewport.content.height, 0), 1)), follow: true)
    }

    @objc private func twoFingerSlid(_ g: UIPanGestureRecognizer) {
        let d = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        if g.state == .began { stopGliding() }
        guard g.state == .changed || g.state == .ended, !isPinching else { return }
        if g.state == .ended { glide(g.velocity(in: self)) } else { scroll(d, at: g.location(in: self)) }
    }

    private var isPinching = false
    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        // With the picture on a monitor, the fingers are not over anything in it: zoom about the pointer.
        let centre = away == nil ? g.location(in: self) : viewport.point(for: pointer)
        guard g.numberOfTouches < 3 else { return }        // three fingers are for swiping
        switch g.state {
        case .began: isPinching = true; pinchCentre = centre
        case .changed:
            viewport.zoom(by: g.scale, around: centre)
            if g.numberOfTouches != 1 { viewport.pan(by: CGPoint(x: centre.x - pinchCentre.x, y: centre.y - pinchCentre.y)); pinchCentre = centre }
            g.scale = 1
        default: isPinching = false
        }
    }

    private func scroll(_ d: CGPoint, at place: CGPoint) {
        guard !isViewOnly, d != .zero else { return }
        if !isTrackpad, pointerTouches == 0 { pointer = viewport.unit(at: place); lastLocalMove = .now; placePointer() }
        send(scroll: d)
    }

    /// Scaled so that what is on the Mac keeps up with the finger, then by the person's own speed.
    private func send(scroll d: CGPoint) {
        guard viewport.isUsable else { return }
        let density = pixelsPerPoint ?? (viewport.content.width > 2600 ? 2 : 1)
        let speed = (UserDefaults.standard.object(forKey: "scrollSpeed") as? Double ?? 1) / (viewport.scale * density)
        remote?.scroll(dx: d.x * speed, dy: d.y * speed, at: pointer)
        onActivity()
    }

    private var gliding: (glide: Glide, link: CADisplayLink)?
    private var touchStoppedGlide = false
    var isGliding: Bool { gliding != nil }

    func glide(_ velocity: CGPoint) {
        stopGliding()
        guard !isViewOnly, let glide = Glide(velocity) else { return }
        let link = CADisplayLink(target: self, selector: #selector(glideOn))
        #if os(visionOS)
        let fastest: Float = 90
        #else
        let fastest = Float(window?.screen.maximumFramesPerSecond ?? 60)
        #endif
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: fastest, preferred: fastest)
        link.add(to: .main, forMode: .common)
        gliding = (glide, link)
    }

    @objc private func glideOn(_ link: CADisplayLink) {
        guard let d = gliding?.glide.step(min(link.targetTimestamp - link.timestamp, 0.05)) else { stopGliding(); return }
        send(scroll: d)
    }

    func stopGliding() { gliding?.link.invalidate(); gliding = nil }

    @objc private func pencilDragged(_ g: UIPanGestureRecognizer) {
        let place = g.location(in: self)
        switch g.state {
        case .began:
            let moved = g.translation(in: self)            // start where the tip first landed, not where it was noticed
            movePointer(to: viewport.unit(at: CGPoint(x: place.x - moved.x, y: place.y - moved.y)))
            dragging = true
            press(.left, true)
            movePointer(to: viewport.unit(at: place))
        case .changed: movePointer(to: viewport.unit(at: place))
        default: if dragging { dragging = false; press(.left, false) }
        }
    }

    // MARK: Mouse and trackpad

    private var mouseButtons = Set<PointerButton>()
    private var hoveringPen = false
    private var pointerTouches: Int { mouseButtons.count }

    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? { .hidden() }

    @objc private func hovered(_ g: UIHoverGestureRecognizer) {
        if g.state == .changed { used() }
        let p = viewport.unit(at: g.location(in: self))
        if takesPen, g.zOffset > 0 || hoveringPen {          // a pencil held above the glass
            hoveringPen = g.state == .began || g.state == .changed
            drawPointer(at: p)
            remote?.pen(hoveringPen ? .hover : .away, at: p, pressure: 0, tilt: .zero, clicks: 1)
        } else if g.state == .began || g.state == .changed, mouseButtons.isEmpty, !dragging { movePointer(to: p) }
    }

    @objc private func wheelTurned(_ g: UIPanGestureRecognizer) {
        used()
        let d = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        if g.state == .began { stopGliding() }
        guard g.state == .changed || g.state == .ended, !isViewOnly else { return }
        if d != .zero { send(scroll: d) }
        if g.state == .ended { glide(g.velocity(in: self)) }
    }

    private func mouse(_ touches: Set<UITouch>, _ event: UIEvent?, ended: Bool) {
        guard let touch = touches.first(where: { $0.type == .indirectPointer }) else { return }
        movePointer(to: viewport.unit(at: touch.location(in: self)))
        var now = Set<PointerButton>()
        if !ended, let mask = event?.buttonMask {
            if mask.contains(.secondary) { now.insert(.right) }
            if mask.contains(.button(3)) { now.insert(.middle) }
            if mask.contains(.primary) || now.isEmpty { now.insert(.left) }
        }
        for button in now.subtracting(mouseButtons) { press(button, true, clicks: max(touch.tapCount, 1)) }
        for button in mouseButtons.subtracting(now) { press(button, false, clicks: max(touch.tapCount, 1)) }
        mouseButtons = now
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchStoppedGlide = isGliding
        stopGliding()
        becomeFirstResponder()
        mouse(touches, event, ended: false)
        pen(touches, .down)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { mouse(touches, event, ended: false); pen(touches, .move) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { mouse(touches, event, ended: true); pen(touches, .up) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { mouse(touches, event, ended: true); pen(touches, .up) }

    // MARK: Keyboard

    /// Shows or hides the on-screen keyboard. A hardware keyboard works either way.
    var showsKeyboard = false { didSet { guard showsKeyboard != oldValue else { return }; becomeFirstResponder(); reloadInputViews() } }
    /// Height of the key row, which sits on top of the keyboard.
    var keyRowHeight: CGFloat = 0 { didSet { if keyRowHeight != oldValue { updateInset() } } }
    private var keyboardHeight: CGFloat = 0
    private let nothing = UIView(frame: .zero)

    override var canBecomeFirstResponder: Bool { !isBlocked && !isAside }
    override var inputView: UIView? { showsKeyboard ? nil : nothing }
    override var inputAssistantItem: UITextInputAssistantItem {
        let item = super.inputAssistantItem
        #if !os(visionOS)
        item.leadingBarButtonGroups = []
        item.trailingBarButtonGroups = []
        #endif
        return item
    }
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }      // no three-finger undo

    var hasText: Bool { true }
    var autocorrectionType: UITextAutocorrectionType { get { .no } set {} }
    var autocapitalizationType: UITextAutocapitalizationType { get { .none } set {} }
    var spellCheckingType: UITextSpellCheckingType { get { .no } set {} }
    var smartQuotesType: UITextSmartQuotesType { get { .no } set {} }
    var smartDashesType: UITextSmartDashesType { get { .no } set {} }
    var smartInsertDeleteType: UITextSmartInsertDeleteType { get { .no } set {} }

    func insertText(_ text: String) {
        used()
        guard !isViewOnly else { return }
        let modifiers = stickyModifiers()
        if modifiers.isEmpty || text == "\n" {
            if text == "\n" { tapKey(0x28) } else { remote?.type(text, modifiers: []) }
        } else if text.lowercased() == "v", modifiers == .command, intercept(KeyPress(hid: KeyPress.v, characters: "v", plain: "v", modifiers: .command)) {
        } else {
            remote?.type(text, modifiers: modifiers)
            if modifiers == .command, let hid = ["c": KeyPress.c, "x": KeyPress.x][text.lowercased()] { _ = intercept(KeyPress(hid: hid, characters: text, plain: text, modifiers: .command)) }
        }
        revealPointer()
        usedStickyModifiers()
    }

    func deleteBackward() { tapKey(0x2A) }

    /// Presses and lets go of one key, with whatever modifiers are switched on in the key row.
    func tapKey(_ hid: Int, _ extra: KeyModifiers = [], character: String = "") {
        used()
        guard !isViewOnly else { return }
        let characters = character.isEmpty && hid == 0x2C ? " " : character
        let press = KeyPress(hid: hid, characters: characters, plain: characters, modifiers: stickyModifiers().union(extra))
        // Paste brings this device's clipboard first, and Copy and Cut fetch the Mac's, as from a keyboard.
        if character.isEmpty || !intercept(press) {
            remote?.key(press, down: true, isRepeat: false)
            remote?.key(press, down: false, isRepeat: false)
        }
        usedStickyModifiers()
    }

    private var pressed = Set<Int>()
    private var repeating: (key: KeyPress, timer: Timer)?

    private func press(from key: UIKey) -> KeyPress {
        var m = stickyModifiers()
        if key.modifierFlags.contains(.shift) { m.insert(.shift) }
        if key.modifierFlags.contains(.control) { m.insert(.control) }
        if key.modifierFlags.contains(.alternate) { m.insert(.option) }
        if key.modifierFlags.contains(.command) { m.insert(.command) }
        if key.modifierFlags.contains(.alphaShift) { m.insert(.capsLock) }
        return KeyPress(hid: key.keyCode.rawValue, characters: key.characters, plain: key.charactersIgnoringModifiers, modifiers: m)
    }

    // The system would also type the character if these reached super, so every key would arrive twice.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        used()
        var others = presses
        for p in presses {
            guard let key = p.key else { continue }
            others.remove(p)
            guard !isViewOnly else { continue }
            let press = press(from: key), isModifier = KeyPress.modifierKeys[press.hid] != nil
            stopRepeating()
            if !isModifier, intercept(press), press.hid == KeyPress.v { usedStickyModifiers(); continue }
            pressed.insert(press.hid)
            remote?.key(press, down: true, isRepeat: false)
            if !isModifier, press.hid != 0x39 { startRepeating(press); usedStickyModifiers() }
        }
        onActivity()
        if !others.isEmpty { super.pressesBegan(others, with: event) }
    }

    private func release(_ presses: Set<UIPress>) -> Set<UIPress> {
        var others = presses
        for p in presses {
            guard let key = p.key else { continue }
            others.remove(p)
            let press = press(from: key)
            if repeating?.key.hid == press.hid { stopRepeating() }
            if pressed.remove(press.hid) != nil { remote?.key(press, down: false, isRepeat: false) }
        }
        return others
    }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let others = release(presses)
        if !others.isEmpty { super.pressesEnded(others, with: event) }
    }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let others = release(presses)
        if !others.isEmpty { super.pressesCancelled(others, with: event) }
    }

    private func startRepeating(_ key: KeyPress) {
        let timer = Timer(fire: .now + 0.4, interval: 0.04, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.remote?.key(key, down: true, isRepeat: true) }
        }
        RunLoop.main.add(timer, forMode: .common)
        repeating = (key, timer)
    }
    private func stopRepeating() { repeating?.timer.invalidate(); repeating = nil }

    override func resignFirstResponder() -> Bool { releaseEverything(); return super.resignFirstResponder() }

    @objc private func keyboardMoved(_ note: Notification) {
        guard let window, let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        #if os(visionOS)
        let here = convert(end, from: window)      // the keyboard floats on its own there
        #else
        let here = convert(window.convert(end, from: window.screen.coordinateSpace), from: window)
        #endif
        keyboardHeight = max(0, bounds.maxY - here.minY)
        updateInset()
    }

    private func updateInset() {
        let covered = away == nil && (keyRowHeight > 0 || showsKeyboard) ? min(keyboardHeight + keyRowHeight, bounds.height * 0.75) : 0
        guard covered != viewport.bottomInset else { return }
        var next = viewport
        next.bottomInset = covered
        if covered > 0 { next.reveal(pointer) }
        viewport = next
    }

    private func revealPointer() { if viewport.bottomInset > 0 { viewport.reveal(pointer) } }

    /// Used until the Mac says what its pointer looks like.
    private static let arrow: CGImage? = UIGraphicsImageRenderer(size: CGSize(width: 34, height: 50)).image { c in
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 3, y: 3))
        for p in [(3, 40), (12, 32), (18, 46), (24, 43), (18, 30), (30, 30)] { path.addLine(to: CGPoint(x: p.0, y: p.1)) }
        path.close()
        path.lineWidth = 3
        UIColor.white.setStroke(); UIColor.black.setFill()
        path.stroke(); path.fill()
    }.cgImage
}

extension ScreenView: UIDropInteractionDelegate {
    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession) -> Bool { !isViewOnly && session.hasItemsConforming(toTypeIdentifiers: ["public.data"]) }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession) -> UIDropProposal { UIDropProposal(operation: .copy) }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
        for provider in session.items.map(\.itemProvider) {
            guard let type = provider.registeredTypeIdentifiers.first else { continue }
            let suggested = provider.suggestedName
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { [weak self] url, _ in
                // The file is only there until this returns, so it is copied first.
                guard let url, let kept = Outbox.keep(url, named: suggested) else { return }
                DispatchQueue.main.async { self?.onFiles([kept]) }
            }
        }
    }
}

/// Notices every touch and takes none of them.
private final class TouchWatcher: UIGestureRecognizer {
    private let touched: () -> Void
    init(_ touched: @escaping () -> Void) {
        self.touched = touched
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { touched(); state = .failed }
}

#if !os(visionOS)
extension ScreenView: UIPencilInteractionDelegate {
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard squeeze.phase == .ended, UIPencilInteraction.preferredSqueezeAction != .ignore else { return }
        used()
        squeezed(at: squeeze.hoverPose?.location)
    }
}
#endif
