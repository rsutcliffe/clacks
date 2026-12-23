import Foundation

public struct PixelRect: Equatable, Sendable {
    public var x: Int, y: Int, width: Int, height: Int
    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    public func union(_ other: PixelRect) -> PixelRect {
        let left = min(x, other.x), top = min(y, other.y)
        return PixelRect(x: left, y: top, width: max(x + width, other.x + other.width) - left,
                         height: max(y + height, other.y + other.height) - top)
    }
}

/// The Mac's screen as BGRA pixels. Decoding writes it and drawing reads it, each inside `withPixels`.
public final class Framebuffer: @unchecked Sendable {
    /// Room for two 6K displays side by side. Anything larger is refused before memory is set aside.
    public static let maxPixels = 48_000_000
    /// The largest texture Metal takes on every supported device.
    public static let maxSide = 16_384

    public let width: Int
    public let height: Int
    private let pixels: UnsafeMutablePointer<UInt32>
    private let lock = NSLock()

    public init(width: Int, height: Int) throws {
        guard (1...Self.maxSide).contains(width), (1...Self.maxSide).contains(height), width * height <= Self.maxPixels else { throw RFBError.badData("screen of \(width) x \(height)") }
        self.width = width
        self.height = height
        pixels = .allocate(capacity: width * height)
        pixels.initialize(repeating: 0xFF00_0000, count: width * height)
    }

    deinit { pixels.deallocate() }

    public func withPixels<T>(_ body: (UnsafeMutablePointer<UInt32>) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(pixels)
    }

    func check(_ r: PixelRect) throws {
        guard r.x >= 0, r.y >= 0, r.width >= 0, r.height >= 0, r.x + r.width <= width, r.y + r.height <= height
        else { throw RFBError.badData("area outside the screen") }
    }

    func copy(_ r: PixelRect, fromX sx: Int, y sy: Int) throws {
        try check(r)
        try check(PixelRect(x: sx, y: sy, width: r.width, height: r.height))
        withPixels { base in
            // Rows go bottom-up when moving down, so an overlapping source is read before it is overwritten.
            let rows = r.y > sy ? Array((0..<r.height).reversed()) : Array(0..<r.height)
            for row in rows {
                memmove(base + (r.y + row) * width + r.x, base + (sy + row) * width + sx, r.width * 4)
            }
        }
    }
}

/// How the Mac is asked to describe colours.
public enum ColourDepth: Sendable, Equatable {
    case full        // 24-bit colour, 3 bytes a pixel in ZRLE
    case reduced     // 16-bit colour, 2 bytes a pixel, for slow links

    var bytesPerPixel: Int { self == .full ? 4 : 2 }
    var bytesPerCompactPixel: Int { self == .full ? 3 : 2 }

    /// The 16-byte pixel format the protocol uses: little-endian true colour.
    var wireFormat: [UInt8] {
        switch self {
        case .full: [32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0]
        case .reduced: [16, 16, 0, 1, 0, 31, 0, 63, 0, 31, 11, 5, 0, 0, 0, 0]
        }
    }

    @inline(__always) static func expand565(_ v: UInt32) -> UInt32 {
        let r = v >> 11 & 31, g = v >> 5 & 63, b = v & 31
        return 0xFF00_0000 | (r << 3 | r >> 2) << 16 | (g << 2 | g >> 4) << 8 | (b << 3 | b >> 2)
    }

    /// Reads one uncompressed pixel.
    @inline(__always) func pixel(_ p: UnsafePointer<UInt8>) -> UInt32 {
        self == .full
            ? 0xFF00_0000 | UInt32(p[2]) << 16 | UInt32(p[1]) << 8 | UInt32(p[0])
            : Self.expand565(UInt32(p[1]) << 8 | UInt32(p[0]))
    }
}

public struct CursorImage: Sendable, Equatable {
    public var width: Int, height: Int, hotX: Int, hotY: Int
    /// BGRA with alpha already multiplied in.
    public var bgra: [UInt8]
    public init(width: Int, height: Int, hotX: Int, hotY: Int, bgra: [UInt8]) {
        self.width = width; self.height = height; self.hotX = hotX; self.hotY = hotY; self.bgra = bgra
    }
}
