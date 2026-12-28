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
    /// Kept in one order. macOS gives its sizes in none, and an unchanged list must compare equal to the last.
    public init(own: ScreenSize, now: ScreenSize, all: [ScreenSize]) {
        self.own = own; self.now = now
        self.all = all.sorted { ($0.width, $0.height, $0.pixelWidth) < ($1.width, $1.height, $1.pixelWidth) }
    }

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

/// Sizes for a screen made to the iPad's shape: its own size first, then two with smaller text.
public enum FittedScreen {
    public static func sizes(width: Int, height: Int) -> [(width: Int, height: Int)] {
        let wide = max(width, height), tall = min(width, height)
        guard wide > 0, tall > 0 else { return [] }
        let base = min(max(Double(wide), 1024), 2048 / 1.5)         // the largest still fits the longest picture sent
        return [1, 1.25, 1.5].map { (Int(base * $0) / 2 * 2, Int(base * $0 * Double(tall) / Double(wide)) / 2 * 2) }
    }
}

public enum FittedWindow {
    /// The size for one app's window on the Mac: the viewer's, or as much of that shape as the screen has room for.
    public static func size(viewer: (width: Int, height: Int), room: CGSize) -> CGSize {
        let wide = Double(max(viewer.width, 1)), tall = Double(max(viewer.height, 1))
        let scale = min(1, room.width / wide, room.height / tall)
        return CGSize(width: (wide * scale).rounded(.down), height: (tall * scale).rounded(.down))
    }
}

public enum FastPicture {
    /// The helper never sends a picture with a longer edge than this.
    public static let longestEdge = 4096
}

/// Where a box being typed in is on the screen shown, each number from 0 to a million. Nothing when there is none.
enum FieldArea {
    static func encode(_ area: CGRect?) -> Data {
        guard let area else { return Data() }
        var w = ByteWriter()
        for value in [area.minX, area.minY, area.width, area.height] { w.u32(UInt32(min(max(value, 0), 1) * 1_000_000)) }
        return w.data
    }
    static func decode(_ data: Data) throws -> CGRect? {
        guard !data.isEmpty else { return nil }
        var r = ByteReader(data)
        let v = try (0..<4).map { _ in Double(min(try r.u32(), 1_000_000)) / 1_000_000 }
        return CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
    }
}

/// The apps open on the Mac, and the one in front, in the same shape as its screens: a number and a name each.
public typealias RunningApps = Displays

/// The Mac's screens, and the one being shown. Only sent when there is a choice.
public struct Displays: Equatable, Sendable {
    public struct One: Equatable, Sendable, Identifiable {
        public var id: UInt32
        public var name: String
        public init(id: UInt32, name: String) { self.id = id; self.name = name }
    }
    public var current: UInt32
    public var all: [One]
    public init(current: UInt32, all: [One]) { self.current = current; self.all = all }

    /// Where the current one comes, from 1.
    public var position: Int { (all.firstIndex { $0.id == current } ?? 0) + 1 }
    public var next: One? { all.isEmpty ? nil : all[position % all.count] }

    func encode() -> Data {
        var w = ByteWriter()
        w.u32(current)
        for one in all.prefix(32) {
            let name = Data(one.name.prefix(30).utf8)
            w.u32(one.id); w.u8(UInt8(name.count)); w.bytes(name)
        }
        return w.data
    }
    static func decode(_ data: Data) throws -> Displays {
        var r = ByteReader(data)
        let current = try r.u32()
        var all: [One] = []
        while !r.remaining.isEmpty, all.count < 32 {
            let id = try r.u32(), length = Int(try r.u8())
            all.append(One(id: id, name: try cleanName(Data(try r.bytes(length)))))
        }
        return Displays(current: current, all: all)
    }
}
