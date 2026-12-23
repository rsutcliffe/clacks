import Foundation

/// A size the Mac's display can run at. `width` and `height` are in points, which decide how large everything looks.
public struct ScreenSize: Codable, Hashable, Sendable {
    public var width: Int, height: Int, pixelWidth: Int
    public init(width: Int, height: Int, pixelWidth: Int) { self.width = width; self.height = height; self.pixelWidth = pixelWidth }
    public var isSharp: Bool { pixelWidth > width }

    var isValid: Bool { (320...16_384).contains(width) && (200...16_384).contains(height) && (width...32_768).contains(pixelWidth) }
}

public struct ScreenSizes: Equatable, Sendable {
    /// What the Mac uses when nobody is visiting.
    public var own: ScreenSize
    public var now: ScreenSize
    public var all: [ScreenSize]
    public init(own: ScreenSize, now: ScreenSize, all: [ScreenSize]) { self.own = own; self.now = now; self.all = all }

    /// What to offer, largest text first. A display with no sharp sizes offers its plain ones.
    public var choices: [ScreenSize] {
        let roomy = all.filter { $0.width >= 1024 }
        let sharp = roomy.filter(\.isSharp)
        return (sharp.isEmpty ? roomy : sharp).sorted { ($0.width, $0.height) < ($1.width, $1.height) }
    }

    /// The nearest in shape and size to a view of this many points, held whichever way is wide.
    public func best(for view: CGSize) -> ScreenSize? {
        let wide = max(view.width, view.height), tall = min(view.width, view.height)
        guard wide > 0, tall > 0 else { return nil }
        func distance(_ s: ScreenSize) -> Double {
            let w = Double(s.width), h = Double(s.height)
            return abs(log(w / wide)) + abs(log((w / h) / (wide / tall)))
        }
        return choices.min { distance($0) < distance($1) }
    }

    /// Nil when there is nothing the other side would accept.
    func encode() -> Data? {
        let good = all.filter(\.isValid)
        guard own.isValid, now.isValid, !good.isEmpty else { return nil }
        var w = ByteWriter()
        for s in [own, now] + good.prefix(Self.limit) { w.u32(UInt32(s.width)); w.u32(UInt32(s.height)); w.u32(UInt32(s.pixelWidth)) }
        return w.data
    }

    static let limit = 256
    static func decode(_ data: Data) throws -> ScreenSizes {
        guard data.count.isMultiple(of: 12), (3...(limit + 2)).contains(data.count / 12) else { throw LinkError.unexpected }
        var r = ByteReader(data)
        let sizes = try (0..<data.count / 12).map { _ in try ScreenSize.read(&r) }
        return ScreenSizes(own: sizes[0], now: sizes[1], all: Array(sizes.dropFirst(2)))
    }
}

extension ScreenSize {
    func encode() -> Data { var w = ByteWriter(); w.u32(UInt32(width)); w.u32(UInt32(height)); w.u32(UInt32(pixelWidth)); return w.data }
    static func read(_ r: inout ByteReader) throws -> ScreenSize {
        let size = ScreenSize(width: Int(try r.u32()), height: Int(try r.u32()), pixelWidth: Int(try r.u32()))
        guard size.isValid else { throw LinkError.unexpected }
        return size
    }
}

public enum FastPicture {
    /// The helper never sends a picture with a longer edge than this.
    public static let longestEdge = 4096
}
