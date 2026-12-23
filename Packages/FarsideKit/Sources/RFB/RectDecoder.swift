import Foundation

/// Turns the rectangles a server sends into pixels. Every read is checked against what actually arrived.
final class RectDecoder {
    enum Encoding {
        static let raw: Int32 = 0, copyRect: Int32 = 1, hextile: Int32 = 5, zlib: Int32 = 6, zrle: Int32 = 16
    }

    private let zlibStream = Inflater()
    private let zrleStream = Inflater()
    var depth = ColourDepth.full

    func decode(_ encoding: Int32, _ r: PixelRect, into screen: Framebuffer, from reader: StreamReader) async throws {
        try screen.check(r)
        switch encoding {
        case Encoding.raw:
            try await raw(r, screen, reader)
        case Encoding.copyRect:
            let x = Int(try await reader.u16()), y = Int(try await reader.u16())
            try screen.copy(r, fromX: x, y: y)
        case Encoding.hextile:
            try await hextile(r, screen, reader)
        case Encoding.zlib:
            let expected = r.width * r.height * depth.bytesPerPixel
            let data = try await compressed(reader, expected: expected)
            let count = try zlibStream.inflate(data, limit: expected)
            guard count == expected else { throw RFBError.badData("Zlib picture") }
            store(UnsafePointer(zlibStream.output), r, screen)
        case Encoding.zrle:
            let tiles = ((r.width + 63) / 64) * ((r.height + 63) / 64)
            let limit = r.width * r.height * (depth.bytesPerCompactPixel + 1) + tiles * (1 + 127 * depth.bytesPerCompactPixel)
            let data = try await compressed(reader, expected: limit)
            let count = try zrleStream.inflate(data, limit: limit)
            try zrle(UnsafeBufferPointer(start: zrleStream.output, count: count), r, screen)
        default:
            throw RFBError.badData("picture format \(encoding)")
        }
    }

    private func compressed(_ reader: StreamReader, expected: Int) async throws -> [UInt8] {
        let length = Int(try await reader.u32())
        // Deflate can grow data slightly, never double it.
        guard length <= expected * 2 + 1024 else { throw RFBError.badData("compressed picture of \(length) bytes") }
        return try await reader.bytes(length)
    }

    private func raw(_ r: PixelRect, _ screen: Framebuffer, _ reader: StreamReader) async throws {
        // In bands, so a big raw update appears as it arrives and needs little memory.
        let rows = max(1, 262_144 / max(1, r.width * depth.bytesPerPixel))
        var y = 0
        while y < r.height {
            let band = PixelRect(x: r.x, y: r.y + y, width: r.width, height: min(rows, r.height - y))
            let data = try await reader.bytes(band.width * band.height * depth.bytesPerPixel)
            data.withUnsafeBufferPointer { if let base = $0.baseAddress { store(base, band, screen) } }
            y += band.height
        }
    }

    private func store(_ source: UnsafePointer<UInt8>, _ r: PixelRect, _ screen: Framebuffer) {
        let size = depth.bytesPerPixel, depth = depth
        screen.withPixels { base in
            var p = source
            for row in 0..<r.height {
                let line = base + (r.y + row) * screen.width + r.x
                for x in 0..<r.width {
                    line[x] = depth.pixel(p)
                    p += size
                }
            }
        }
    }

    private func hextile(_ r: PixelRect, _ screen: Framebuffer, _ reader: StreamReader) async throws {
        var background: UInt32 = 0xFF00_0000, foreground: UInt32 = 0xFFFF_FFFF
        let size = depth.bytesPerPixel
        func colour() async throws -> UInt32 { try await reader.bytes(size).withUnsafeBufferPointer { depth.pixel($0.baseAddress!) } }

        for ty in stride(from: 0, to: r.height, by: 16) {
            for tx in stride(from: 0, to: r.width, by: 16) {
                let tile = PixelRect(x: r.x + tx, y: r.y + ty, width: min(16, r.width - tx), height: min(16, r.height - ty))
                let kind = try await reader.u8()
                if kind & 1 != 0 { try await raw(tile, screen, reader); continue }
                if kind & 2 != 0 { background = try await colour() }
                if kind & 4 != 0 { foreground = try await colour() }
                fill(tile, background, screen)
                guard kind & 8 != 0 else { continue }
                for _ in 0..<(try await reader.u8()) {
                    let ink = kind & 16 != 0 ? try await colour() : foreground
                    let position = try await reader.u8(), extent = try await reader.u8()
                    let part = PixelRect(x: tile.x + Int(position >> 4), y: tile.y + Int(position & 15),
                                         width: Int(extent >> 4) + 1, height: Int(extent & 15) + 1)
                    guard part.x + part.width <= tile.x + tile.width, part.y + part.height <= tile.y + tile.height
                    else { throw RFBError.badData("Hextile picture") }
                    fill(part, ink, screen)
                }
            }
        }
    }

    private func fill(_ r: PixelRect, _ colour: UInt32, _ screen: Framebuffer) {
        screen.withPixels { base in
            for row in 0..<r.height {
                (base + (r.y + row) * screen.width + r.x).update(repeating: colour, count: r.width)
            }
        }
    }

    // MARK: ZRLE, which is what a Mac sends

    private func zrle(_ data: UnsafeBufferPointer<UInt8>, _ r: PixelRect, _ screen: Framebuffer) throws {
        guard r.width > 0, r.height > 0 else { return }
        let size = depth.bytesPerCompactPixel, depth = depth, stride = screen.width
        var at = 0
        let end = data.count
        guard let bytes = data.baseAddress, end > 0 else { throw RFBError.badData("ZRLE picture") }

        @inline(__always) func need(_ count: Int) throws {
            guard end - at >= count else { throw RFBError.badData("ZRLE picture") }
        }
        @inline(__always) func colour() -> UInt32 {     // call `need` first
            defer { at += size }
            return depth.pixel(bytes + at)
        }

        try withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 128) { palette in
            palette.initialize(repeating: 0xFF00_0000)
            try screen.withPixels { base in
                for ty in Swift.stride(from: 0, to: r.height, by: 64) {
                    let h = min(64, r.height - ty)
                    for tx in Swift.stride(from: 0, to: r.width, by: 64) {
                        let w = min(64, r.width - tx)
                        let tile = base + (r.y + ty) * stride + r.x + tx
                        try need(1)
                        let kind = Int(bytes[at])
                        at += 1

                        switch kind {
                        case 0:
                            try need(w * h * size)
                            for row in 0..<h {
                                let line = tile + row * stride
                                for x in 0..<w { line[x] = colour() }
                            }
                        case 1:
                            try need(size)
                            let ink = colour()
                            for row in 0..<h { (tile + row * stride).update(repeating: ink, count: w) }
                        case 2...16:
                            try need(kind * size)
                            for i in 0..<kind { palette[i] = colour() }
                            let bits = kind == 2 ? 1 : kind <= 4 ? 2 : 4
                            let mask = (1 << bits) - 1
                            let rowBytes = (w * bits + 7) / 8
                            try need(rowBytes * h)
                            for row in 0..<h {
                                let line = tile + row * stride
                                for x in 0..<w {
                                    let bit = x * bits
                                    let index = Int(bytes[at + bit >> 3]) >> (8 - bits - bit & 7) & mask
                                    guard index < kind else { throw RFBError.badData("ZRLE palette") }
                                    line[x] = palette[index]
                                }
                                at += rowBytes
                            }
                        case 128, 130...255:
                            let entries = kind - 128
                            try need(entries * size)
                            for i in 0..<entries { palette[i] = colour() }
                            var x = 0, y = 0, left = w * h
                            while left > 0 {
                                let ink: UInt32
                                var hasLength = true
                                if entries == 0 {
                                    try need(size)
                                    ink = colour()
                                } else {
                                    try need(1)
                                    let index = Int(bytes[at])
                                    at += 1
                                    hasLength = index & 128 != 0
                                    guard index & 127 < entries else { throw RFBError.badData("ZRLE palette") }
                                    ink = palette[index & 127]
                                }
                                var run = 1
                                if hasLength {
                                    var part: Int
                                    repeat {
                                        try need(1)
                                        part = Int(bytes[at])
                                        at += 1
                                        run += part
                                    } while part == 255
                                }
                                guard run <= left else { throw RFBError.badData("ZRLE run") }
                                left -= run
                                while run > 0 {
                                    let part = min(run, w - x)
                                    (tile + y * stride + x).update(repeating: ink, count: part)
                                    run -= part
                                    x += part
                                    if x == w { x = 0; y += 1 }
                                }
                            }
                        default:
                            throw RFBError.badData("ZRLE tile")
                        }
                    }
                }
            }
        }
    }
}
