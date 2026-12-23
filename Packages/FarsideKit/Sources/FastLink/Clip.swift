import Foundation

/// What is on a clipboard: plain text, and the richer forms of it that travel with it.
public struct Clip: Equatable, Sendable {
    public var text: String?, url: String?
    public var rtf: Data?, html: Data?, png: Data?

    public init(text: String? = nil, url: String? = nil, rtf: Data? = nil, html: Data? = nil, png: Data? = nil) {
        self.text = text; self.url = url; self.rtf = rtf; self.html = html; self.png = png
    }

    /// The largest one that is sent, everything counted.
    public static let limit = 8 * 1024 * 1024

    public var isEmpty: Bool { text == nil && url == nil && rtf == nil && html == nil && png == nil }
    /// More than plain text can carry.
    public var isRich: Bool { url != nil || rtf != nil || html != nil || png != nil }

    private var parts: [Data?] { [text.map { Data($0.utf8) }, url.map { Data($0.utf8) }, rtf, html, png] }
    public var size: Int { parts.reduce(0) { $0 + ($1?.count ?? 0) } }

    func encode() -> Data {
        var w = ByteWriter()
        for (kind, part) in parts.enumerated() {
            guard let part else { continue }
            w.u8(UInt8(kind)); w.u32(UInt32(part.count)); w.bytes(part)
        }
        return w.data
    }

    static func decode(_ data: Data) throws -> Clip {
        guard data.count <= limit + 64 else { throw LinkError.tooLarge }
        var r = ByteReader(data), clip = Clip()
        while !r.remaining.isEmpty {
            let kind = try r.u8()
            let part = try r.bytes(Int(try r.u32()))
            switch kind {
            case 0: clip.text = String(decoding: part, as: UTF8.self)
            case 1: clip.url = String(decoding: part, as: UTF8.self)
            case 2: clip.rtf = part
            case 3: clip.html = part
            case 4: clip.png = part
            default: break                              // a newer kind: the rest still counts
            }
        }
        return clip
    }
}
