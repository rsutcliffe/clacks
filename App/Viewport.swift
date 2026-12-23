import CoreGraphics

/// Which part of the Mac's screen is visible, and where. Points on the Mac are 0...1 across and down.
struct Viewport: Equatable {
    /// The Mac's screen in pixels.
    var content = CGSize.zero { didSet { if content != oldValue { zoom = 1; centre = CGPoint(x: 0.5, y: 0.5) } } }
    var bounds = CGSize.zero { didSet { clamp() } }
    /// Covered by the on-screen keyboard and the key row.
    var bottomInset: CGFloat = 0 { didSet { clamp() } }
    /// 1 shows the whole screen.
    private(set) var zoom: CGFloat = 1
    private var centre = CGPoint(x: 0.5, y: 0.5)

    var isUsable: Bool { content.width > 0 && content.height > 0 && bounds.width > 0 && bounds.height > 0 }
    var isZoomed: Bool { zoom > 1.01 }
    private var fit: CGFloat { isUsable ? min(bounds.width / content.width, bounds.height / content.height) : 1 }
    private var longestZoom: CGFloat { max(4, 2 / fit) }
    /// Points on this device for each pixel on the Mac.
    var scale: CGFloat { fit * zoom }
    private var visibleHeight: CGFloat { max(bounds.height - bottomInset, 1) }

    /// Where the whole Mac screen sits in the view. Most of it can be outside.
    var rect: CGRect {
        let size = CGSize(width: content.width * scale, height: content.height * scale)
        return CGRect(x: bounds.width / 2 - centre.x * size.width, y: visibleHeight / 2 - centre.y * size.height, width: size.width, height: size.height)
    }

    func unit(at p: CGPoint) -> CGPoint {
        let r = rect
        guard r.width > 0, r.height > 0 else { return .zero }
        return CGPoint(x: min(max((p.x - r.minX) / r.width, 0), 1), y: min(max((p.y - r.minY) / r.height, 0), 1))
    }

    func point(for unit: CGPoint) -> CGPoint {
        let r = rect
        return CGPoint(x: r.minX + unit.x * r.width, y: r.minY + unit.y * r.height)
    }

    /// Zooms while keeping what is under `p` in place.
    mutating func zoom(by factor: CGFloat, around p: CGPoint) {
        guard isUsable else { return }
        let anchor = unit(at: p)
        zoom = min(max(zoom * factor, 1), longestZoom)
        let r = rect
        centre.x += (r.minX + anchor.x * r.width - p.x) / r.width
        centre.y += (r.minY + anchor.y * r.height - p.y) / r.height
        clamp()
    }

    mutating func pan(by d: CGPoint) {
        guard isUsable else { return }
        centre.x -= d.x / rect.width
        centre.y -= d.y / rect.height
        clamp()
    }

    mutating func showAll() { zoom = 1; clamp() }

    /// Comes closer to a box being typed in, `area` in 0...1, until it nearly fills the width, and never more than
    /// three times. A box too wide to fit is shown from its left, where the typing starts.
    mutating func follow(_ area: CGRect) {
        guard isUsable, area.width > 0 else { return }
        zoom = min(max(bounds.width * 0.9 / (area.width * content.width * fit), 1), min(3, longestZoom))
        let visible = bounds.width / (content.width * scale)                  // how much of the Mac's width is now in view
        centre = CGPoint(x: area.width > visible ? area.minX + visible * 0.45 : area.midX, y: area.midY)
        clamp()
    }

    /// Moves just enough to keep `unit` away from the edges of what can be seen.
    mutating func reveal(_ unit: CGPoint, margin: CGFloat = 60) {
        guard isUsable else { return }
        let p = point(for: unit), mx = min(margin, bounds.width / 4), my = min(margin, visibleHeight / 4)
        var d = CGPoint.zero
        if p.x < mx { d.x = mx - p.x } else if p.x > bounds.width - mx { d.x = bounds.width - mx - p.x }
        if p.y < my { d.y = my - p.y } else if p.y > visibleHeight - my { d.y = visibleHeight - my - p.y }
        if d != .zero { pan(by: d) }
    }

    private mutating func clamp() {
        guard isUsable else { return }
        func held(_ c: CGFloat, _ size: CGFloat, _ visible: CGFloat) -> CGFloat {
            guard size > visible else { return 0.5 }
            return min(max(c, visible / 2 / size), 1 - visible / 2 / size)
        }
        centre = CGPoint(x: held(centre.x, content.width * scale, bounds.width), y: held(centre.y, content.height * scale, visibleHeight))
    }
}
