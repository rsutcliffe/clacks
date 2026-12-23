import FastLink
import CoreGraphics
import FastLink
import CoreText
import FastLink
import Foundation

/// A drawn desktop that reacts to input, so the app can be tested without touching a real Mac.
/// Everything that happens is listed on the desktop itself and passed to `onLog`.
public final class FakeDesktop: @unchecked Sendable {
    public enum Click: String, Sendable { case left, right, middle }

    private let lock = NSLock()
    private var context: CGContext
    private var needsDrawing = true
    private var changes = 1
    private var log: [String] = []

    public private(set) var width: Int, height: Int
    private let smallSize: (Int, Int), largeSize: (Int, Int)
    private var pointer = CGPoint(x: 300, y: 300)
    private var held: Click?
    private var window = CGRect(x: 1000, y: 260, width: 900, height: 620)
    private var grab: CGPoint?
    private var clicks = 0, scroll = 0.0
    private var typed = "", clipboard = ""
    private var copied: Clip?, lastReceived: Clip?
    /// Something richer than text copied on the pretend Mac.
    public func copy(_ clip: Clip) { lock.withLock { copied = clip } }
    func takeCopied() -> Clip? { lock.withLock { defer { copied = nil }; return copied } }
    func received(_ clip: Clip) { lock.withLock { lastReceived = clip } }
    public var receivedClip: Clip? { lock.withLock { lastReceived } }
    private var menu: CGPoint?
    private var animating: Bool
    private let artwork: [UInt32]
    public var onLog: (@Sendable (String) -> Void)?
    /// The person pressed "Drop the connection" on the desktop.
    public var onDrop: (@Sendable () -> Void)?

    public init(width: Int = 3024, height: Int = 1964, animating: Bool = false, artwork: Bool = false) {
        self.width = width; self.height = height; self.animating = animating || artwork
        self.artwork = artwork ? Self.makeArtwork() : []
        largeSize = (width, height)
        smallSize = (width * 2 / 3, height * 2 / 3)
        context = Self.makeContext(width, height)
    }

    // MARK: State for tests

    public var events: [String] { lock.withLock { log } }
    public var typedText: String { lock.withLock { typed } }
    public var clipboardText: String { lock.withLock { clipboard } }
    public var clickCount: Int { lock.withLock { clicks } }
    public var pointerPosition: CGPoint { lock.withLock { pointer } }
    /// Goes up whenever the picture changes.
    public var version: Int { lock.withLock { if animating { changes += 1; needsDrawing = true }; return changes } }

    // MARK: Input, in pixels

    public func move(to p: CGPoint) {
        change("move \(Int(p.x)),\(Int(p.y))", logged: false) {
            pointer = p
            if let grab { window.origin = CGPoint(x: p.x - grab.x, y: p.y - grab.y) }
            return grab != nil
        }
    }

    public func button(_ button: Click, down: Bool, at p: CGPoint) {
        var action: (() -> Void)?
        change("\(button.rawValue) \(down ? "down" : "up") \(Int(p.x)),\(Int(p.y))") {
            pointer = p
            held = down ? button : nil
            guard down else { grab = nil; return true }
            menu = button == .right ? p : nil
            guard button == .left else { return true }
            if window.contains(p), p.y < window.minY + 70 { grab = CGPoint(x: p.x - window.minX, y: p.y - window.minY) }
            switch buttons.first(where: { $0.1.contains(p) })?.0 {
            case "Click me": clicks += 1
            case "Resize": resizeLocked()
            case "Animate": animating.toggle()
            case "Drop": action = { [onDrop] in onDrop?() }
            default: break
            }
            return true
        }
        action?()
    }

    public func scroll(by lines: Double) { change("scroll \(lines)") { scroll += lines; return true } }

    public func type(_ text: String, note: String = "") {
        change("type \(text.debugDescription)\(note)") { typed = String((typed + text).suffix(400)); return true }
    }

    public func deleteBack() { change("delete") { _ = typed.popLast(); return true } }
    public func note(_ text: String) { change(text) { true } }
    public func setClipboard(_ text: String) { change("clipboard \(text.debugDescription)") { clipboard = text; return true } }
    public func resize() { change("resize") { resizeLocked(); return true } }

    private func resizeLocked() { setSizeLocked((width, height) == largeSize ? smallSize : largeSize) }
    private func setSizeLocked(_ size: (Int, Int)) {
        (width, height) = size
        context = Self.makeContext(width, height)
    }

    /// Sizes in points, at two pixels each, like a Retina display.
    public var sizes: [(Int, Int)] { [largeSize, smallSize, (2560, 1600), (2360, 1640)].map { ($0.0 / 2, $0.1 / 2) } }
    public func useSize(_ points: (Int, Int)) { change("size \(points.0)x\(points.1)") { setSizeLocked((points.0 * 2, points.1 * 2)); return true } }

    private func change(_ entry: String, logged: Bool = true, _ body: () -> Bool) {
        let report = lock.withLock {
            if body() || logged { changes += 1; needsDrawing = true }
            if logged { log.append(entry); if log.count > 5000 { log.removeFirst(1000) } }
            return logged ? onLog : nil
        }
        report?(entry)
    }

    // MARK: Drawing

    /// The current picture as BGRA rows of `width` pixels.
    public func withPicture<T>(_ body: (UnsafePointer<UInt32>, _ width: Int, _ height: Int) throws -> T) rethrows -> T {
        try lock.withLock {
            if needsDrawing { draw(); needsDrawing = false }
            return try body(context.data!.assumingMemoryBound(to: UInt32.self), width, height)
        }
    }

    private static func makeContext(_ width: Int, _ height: Int) -> CGContext {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        return context
    }

    /// Where the desktop's buttons are, for tests that press them.
    public var buttons: [(String, CGRect)] {
        ["Click me", "Resize", "Animate", "Drop"].enumerated().map { ($1, CGRect(x: 80, y: 180 + $0 * 130, width: 320, height: 96)) }
    }

    private func fill(_ rect: CGRect, _ r: Double, _ g: Double, _ b: Double, radius: CGFloat = 0) {
        context.setFillColor(red: r, green: g, blue: b, alpha: 1)
        context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.fillPath()
    }

    private func text(_ string: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 30, white: CGFloat = 0.1) {
        let font = CTFontCreateWithName("Helvetica Neue" as CFString, size, nil)
        let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: CGColor(gray: white, alpha: 1)] as CFDictionary
        context.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, string as CFString, attributes)!), context)
    }

    /// Where a page of artwork shows when it was drawn, as milliseconds in the colour of these pixels.
    public static let clock = (x: 4, y: 204)
    public static func milliseconds() -> UInt32 { UInt32(UInt64(Date.now.timeIntervalSince1970 * 1000) & 0xFF_FFFF) }
    private static let side = 512

    /// Soft colour with grain, which compresses about as badly as game artwork.
    private static func makeArtwork() -> [UInt32] {
        var seed: UInt32 = 7
        return (0..<(side * side)).map { i in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let x = Double(i % side), y = Double(i / side), grain = Double(seed >> 28)
            func part(_ a: Double, _ b: Double) -> UInt32 { UInt32(120 + 90 * sin(x / a + y / b) + grain) }
            return part(60, 90) << 16 | part(110, 50) << 8 | part(80, 140)
        }
    }

    /// A whole page of pictures, scrolling at 1,500 pixels a second.
    private func drawArtwork() {
        let pixels = context.data!.assumingMemoryBound(to: UInt32.self), now = Self.milliseconds(), offset = Int(now) * 3 / 2, side = Self.side
        artwork.withUnsafeBufferPointer { art in
            for y in 200..<(height - 100) {
                let row = art.baseAddress! + (y + offset) % side * side
                for x in stride(from: 0, to: width, by: side) { memcpy(pixels + y * width + x, row, min(side, width - x) * 4) }
            }
        }
        for y in 200..<208 { for x in 0..<8 { pixels[y * width + x] = now } }
    }

    private func draw() {
        if !artwork.isEmpty { drawArtwork(); return }
        let w = CGFloat(width), h = CGFloat(height)
        let gradient = CGGradient(colorsSpace: nil, colors: [CGColor(red: 0.11, green: 0.24, blue: 0.40, alpha: 1), CGColor(red: 0.62, green: 0.44, blue: 0.52, alpha: 1)] as CFArray, locations: nil)!
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: w, y: h), options: [])
        fill(CGRect(x: 0, y: 0, width: w, height: 60), 0.94, 0.94, 0.95)
        text("FakeMac   File   Edit   View   Window   Help", 36, 41, size: 28)
        for (name, rect) in buttons {
            fill(rect, 0.98, 0.98, 0.98, radius: 20)
            text(name == "Click me" ? "Click me: \(clicks)" : name, rect.minX + 34, rect.minY + 60, size: 34)
        }

        fill(window, 0.97, 0.97, 0.98, radius: 24)
        fill(CGRect(x: window.minX, y: window.minY, width: window.width, height: 70), 0.86, 0.87, 0.89, radius: 24)
        for (i, c) in [(0.98, 0.37, 0.35), (0.98, 0.74, 0.20), (0.20, 0.78, 0.35)].enumerated() {
            fill(CGRect(x: window.minX + 28 + CGFloat(i) * 42, y: window.minY + 22, width: 26, height: 26), c.0, c.1, c.2, radius: 13)
        }
        text("Notes (drag me by this bar)", window.minX + 180, window.minY + 45, size: 28)
        var line = "", y = window.minY + 130
        for character in typed.suffix(300) + "|" {
            if character == "\n" || line.count >= 44 { text(line, window.minX + 40, y, size: 34); y += 48; line = "" }
            if character != "\n" { line.append(character) }
        }
        text(line, window.minX + 40, y, size: 34)

        let list = CGRect(x: 80, y: 760, width: 760, height: 520)
        context.saveGState()
        context.clip(to: list)
        fill(list, 1, 1, 1)
        for row in 0..<200 {
            let top = list.minY + CGFloat(row) * 64 - CGFloat(scroll) * 64
            guard top > list.minY - 64, top < list.maxY else { continue }
            if row.isMultiple(of: 2) { fill(CGRect(x: list.minX, y: top, width: list.width, height: 64), 0.94, 0.95, 0.97) }
            text("Row \(row)", list.minX + 30, top + 42)
        }
        context.restoreGState()

        text("Clipboard: \(clipboard.prefix(60))", 80, 1340, size: 28, white: 1)
        for (i, entry) in log.suffix(8).enumerated() { text(entry, 1000, 960 + CGFloat(i) * 42, size: 28, white: 1) }
        if animating {
            let t = Date.now.timeIntervalSinceReferenceDate
            for i in 0..<12 {
                let x = (sin(t * 1.7 + Double(i)) + 1) / 2 * (w - 200), y = (cos(t * 1.3 + Double(i) * 1.9) + 1) / 2 * (h - 200)
                fill(CGRect(x: x, y: y, width: 200, height: 200), 0.3 + Double(i) / 18, 0.4, 0.9 - Double(i) / 16, radius: 40)
            }
            text(Date.now.formatted(.dateTime.hour().minute().second().secondFraction(.fractional(3))), w - 700, 160, size: 72, white: 1)
        }
        if let menu {
            fill(CGRect(x: menu.x, y: menu.y, width: 340, height: 190), 0.95, 0.95, 0.96, radius: 16)
            for (i, item) in ["Copy", "Paste", "Get Info"].enumerated() { text(item, menu.x + 30, menu.y + 48 + CGFloat(i) * 58) }
        }
    }
}
