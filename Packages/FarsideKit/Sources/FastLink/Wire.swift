// The messages between the iPad and the Mac helper. Each one is [1 byte type][4 byte length][payload].
// The framing, pointer messages and TLS setup come from TBDisplay (MIT, same author).

import CoreGraphics
import Foundation
import Network

public enum FastLinkInfo {
    public static let port: UInt16 = 47810
    public static let pairingPort: UInt16 = 47811
    public static let serviceType = "_farside._tcp"
    static let version: UInt32 = 1
    static let maxMessage = 32 * 1024 * 1024
    static let maxClipboard = 1024 * 1024
}

public enum LinkError: Error, Equatable, LocalizedError {
    case truncated, tooLarge, unexpected, closed
    case refused(String)
    case unreachable(String)

    public var errorDescription: String? {
        switch self {
        case .truncated, .tooLarge, .unexpected: "The Mac helper sent something the app could not read."
        case .closed: "The Mac helper closed the connection."
        case .refused(let why), .unreachable(let why): why
        }
    }
}

enum MessageType: UInt8 {
    case hello = 1, videoConfig, videoFrame, keyframeRequest, heartbeat, frameReceived, input
    case pairCommit, pairResponse, pairReveal, pairSealed, pairReject
    case ended, pointer, pointerShape, clipboard
    case screenSizes, useScreenSize          // only between two sides that both know them
    case covered                              // only to a client that says it knows it
    case soundReady, setSound, sound, wakeInfo    // likewise
    case wake, woken                          // `wake` may come first instead of `hello`
    case capabilities                         // both ways, only once each side knows the other speaks them
    case soundPacket                          // compressed sound, only to a client that can take it
    case viewSize                             // to a helper that can fit its screen to the viewer
    case viewer                               // to a helper that fits its picture to who is looking
    case addresses                            // other ways to reach this Mac
    case displays, useDisplay                 // the Mac's screens, and switching between them
    case quic                                 // the fingerprint of the helper's certificate, for a second way in
    case proof, channel                       // over QUIC: the paired device's proof, and what a further stream is for
    case apps, useApp                         // the apps open on the Mac, and bringing one to the front
    case focus                                // where the box being typed in is
    case window                               // one app's window on its own: the app's number, or 0 for the whole screen
    case clip                                 // a picture, a link or styled text, with its plain text
    case fileStart, fileData, fileEnd, fileDone    // a file from the iPad, and what became of it
    case micReady, mic                        // whether the Mac can be spoken to, and the iPad's microphone, compressed
    case locked                               // whether the Mac is at its lock screen
    case timing                               // how long a frame takes from capture to reaching the iPad, in ms
    case menus, openMenu, menuItems, chooseMenu    // the front app's menu bar, one menu's lines, and picking one
    case wantPictures, picture               // a small picture of each open app's front window
    case wantApplications, applications, launch    // every installed app, and opening one of them
    case helperVersion                        // which Clacks Helper this is
    case ping, pong                           // timing the link, only to a helper that says it answers
    case clipAck                              // the clipboard is set, to a client that knows `quicStreams`
    case filePlace                            // where the next file should end up, only to a helper that says it asks
    case health                               // one byte: whether the Mac lets the helper click and type
    case searchFiles, searchResults, fetchFile, fetchFileData, fetchFileDone
}

/// Which Clacks Helper is running, or is carried in the app: `1.0 251`, the version and then the build.
public struct HelperVersion: Codable, Equatable, Sendable {
    public var version: String
    public var build: Int
    public init(version: String, build: Int) { self.version = version; self.build = build }

    /// Nil for anything that is not the two parts.
    public init?(text: String) {
        let parts = text.split(whereSeparator: \.isWhitespace)
        guard parts.count == 2, parts[0].count <= 32, let build = Int(parts[1]) else { return nil }
        self.init(version: String(parts[0]), build: build)
    }

    public var text: String { "\(version) \(build)" }
}

struct ByteWriter {
    var data = Data()
    mutating func u8(_ v: UInt8) { data.append(v) }
    mutating func u16(_ v: UInt16) { u8(UInt8(v >> 8)); u8(UInt8(v & 0xFF)) }
    mutating func u32(_ v: UInt32) { u16(UInt16(v >> 16)); u16(UInt16(v & 0xFFFF)) }
    mutating func i32(_ v: Int32) { u32(UInt32(bitPattern: v)) }
    mutating func u64(_ v: UInt64) { u32(UInt32(v >> 32)); u32(UInt32(v & 0xFFFF_FFFF)) }
    mutating func bytes(_ d: Data) { data.append(d) }
}

struct ByteReader {
    private let data: Data
    private var offset: Int
    init(_ data: Data) { self.data = data; offset = data.startIndex }
    var remaining: Data { data[offset...] }

    mutating func bytes(_ n: Int) throws -> Data {
        guard n >= 0, data.endIndex - offset >= n else { throw LinkError.truncated }
        defer { offset += n }
        return data[offset..<(offset + n)]
    }
    mutating func u8() throws -> UInt8 { try bytes(1).first! }
    mutating func u16() throws -> UInt16 { try bytes(2).reduce(0) { $0 << 8 | UInt16($1) } }
    mutating func u32() throws -> UInt32 { try bytes(4).reduce(0) { $0 << 8 | UInt32($1) } }
    mutating func i32() throws -> Int32 { Int32(bitPattern: try u32()) }
    mutating func u64() throws -> UInt64 { try bytes(8).reduce(0) { $0 << 8 | UInt64($1) } }
}

func frame(_ type: MessageType, _ payload: Data = Data()) -> Data {
    var w = ByteWriter()
    w.u8(type.rawValue); w.u32(UInt32(payload.count)); w.bytes(payload)
    return w.data
}

/// Where something is on the shared display, in millionths of its width and height.
public struct ScreenPoint: Equatable, Sendable {
    public var x: UInt32, y: UInt32
    public init(x: UInt32, y: UInt32) { self.x = min(x, 1_000_000); self.y = min(y, 1_000_000) }
    /// From 0...1 across and down.
    public init(_ point: CGPoint) {
        self.init(x: UInt32(min(max(point.x, 0), 1) * 1_000_000), y: UInt32(min(max(point.y, 0), 1) * 1_000_000))
    }
    public var unit: CGPoint { CGPoint(x: Double(x) / 1_000_000, y: Double(y) / 1_000_000) }
}

public enum PointerButton: UInt8, Sendable { case left = 0, right, middle }

/// Modifier keys, one bit each.
public struct KeyModifiers: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let shift = KeyModifiers(rawValue: 1), control = KeyModifiers(rawValue: 2)
    public static let option = KeyModifiers(rawValue: 4), command = KeyModifiers(rawValue: 8), capsLock = KeyModifiers(rawValue: 16)
}

/// What a pencil is doing: touching, held just above the glass, or gone.
public enum PenPhase: UInt8, Sendable { case down = 0, move, up, hover, away }

public enum InputEvent: Equatable, Sendable {
    case move(ScreenPoint)
    case button(PointerButton, down: Bool, clicks: UInt8, at: ScreenPoint)
    /// Points to scroll, positive when the content should move down and right.
    case scroll(dx: Int32, dy: Int32, at: ScreenPoint)
    /// A key by its Mac key code, which keeps its place on the keyboard whatever the layout.
    case key(code: UInt16, down: Bool, modifiers: KeyModifiers, isRepeat: Bool)
    /// Typed text, or one character with modifiers held.
    case text(String, modifiers: KeyModifiers)
    // The rest only to a helper that says it takes them.
    /// The mouse moved this far, for programs that care how far and not where.
    case nudge(dx: Int32, dy: Int32)
    /// A button where the Mac's pointer already is.
    case press(PointerButton, down: Bool)
    /// A pencil. Pressure is 0...65535. Tilt is -1000...1000, right and up.
    case pen(PenPhase, at: ScreenPoint, pressure: UInt16, tiltX: Int32, tiltY: Int32, clicks: UInt8)

    static let maxText = 4096

    func encode() -> Data {
        var w = ByteWriter()
        switch self {
        case .move(let p): w.u8(1); w.u32(p.x); w.u32(p.y)
        case .button(let b, let down, let clicks, let p): w.u8(2); w.u8(b.rawValue); w.u8(down ? 1 : 0); w.u8(clicks); w.u32(p.x); w.u32(p.y)
        case .scroll(let dx, let dy, let p): w.u8(3); w.i32(dx); w.i32(dy); w.u32(p.x); w.u32(p.y)
        case .key(let code, let down, let m, let again): w.u8(4); w.u16(code); w.u8(down ? 1 : 0); w.u8(m.rawValue); w.u8(again ? 1 : 0)
        case .text(let text, let m): w.u8(5); w.u8(m.rawValue); w.bytes(Data(text.utf8))
        case .nudge(let dx, let dy): w.u8(6); w.i32(dx); w.i32(dy)
        case .press(let b, let down): w.u8(7); w.u8(b.rawValue); w.u8(down ? 1 : 0)
        case .pen(let phase, let p, let pressure, let x, let y, let clicks):
            w.u8(8); w.u8(phase.rawValue); w.u32(p.x); w.u32(p.y); w.u16(pressure); w.i32(x); w.i32(y); w.u8(clicks)
        }
        return w.data
    }

    static func decode(_ data: Data) throws -> InputEvent {
        var r = ByteReader(data)
        func point() throws -> ScreenPoint { ScreenPoint(x: try r.u32(), y: try r.u32()) }
        switch try r.u8() {
        case 1: return .move(try point())
        case 2:
            guard let button = PointerButton(rawValue: try r.u8()) else { throw LinkError.unexpected }
            return .button(button, down: try r.u8() != 0, clicks: min(max(try r.u8(), 1), 3), at: try point())
        case 3:
            let dx = try r.i32(), dy = try r.i32()
            guard (-10_000...10_000).contains(dx), (-10_000...10_000).contains(dy) else { throw LinkError.unexpected }
            return .scroll(dx: dx, dy: dy, at: try point())
        case 4:
            let code = try r.u16()
            guard code <= 0x7F else { throw LinkError.unexpected }
            return .key(code: code, down: try r.u8() != 0, modifiers: KeyModifiers(rawValue: try r.u8()), isRepeat: try r.u8() != 0)
        case 5:
            let modifiers = KeyModifiers(rawValue: try r.u8())
            guard r.remaining.count <= maxText else { throw LinkError.tooLarge }
            return .text(String(decoding: r.remaining, as: UTF8.self), modifiers: modifiers)
        case 6:
            let dx = try r.i32(), dy = try r.i32()
            guard (-10_000...10_000).contains(dx), (-10_000...10_000).contains(dy) else { throw LinkError.unexpected }
            return .nudge(dx: dx, dy: dy)
        case 7:
            guard let button = PointerButton(rawValue: try r.u8()) else { throw LinkError.unexpected }
            return .press(button, down: try r.u8() != 0)
        case 8:
            guard let phase = PenPhase(rawValue: try r.u8()) else { throw LinkError.unexpected }
            let p = try point(), pressure = try r.u16(), x = try r.i32(), y = try r.i32()
            guard (-1000...1000).contains(x), (-1000...1000).contains(y) else { throw LinkError.unexpected }
            return .pen(phase, at: p, pressure: pressure, tiltX: x, tiltY: y, clicks: min(max(try r.u8(), 1), 3))
        default: throw LinkError.unexpected
        }
    }
}

/// Where the Mac's own pointer is. The iPad draws it, so it never waits for a video frame.
public struct PointerPosition: Equatable, Sendable {
    public var visible: Bool
    public var point: ScreenPoint
    public init(visible: Bool, point: ScreenPoint) { self.visible = visible; self.point = point }

    func encode() -> Data { var w = ByteWriter(); w.u8(visible ? 1 : 0); w.u32(point.x); w.u32(point.y); return w.data }
    static func decode(_ data: Data) throws -> PointerPosition {
        var r = ByteReader(data)
        return PointerPosition(visible: try r.u8() != 0, point: ScreenPoint(x: try r.u32(), y: try r.u32()))
    }
}

/// What the pointer looks like: a PNG, its tip in pixels, and its size as pixels of the shared display.
public struct PointerShape: Equatable, Sendable {
    public var hotX: UInt16, hotY: UInt16, width: UInt16, height: UInt16
    public var png: Data
    public init(hotX: UInt16, hotY: UInt16, width: UInt16, height: UInt16, png: Data) {
        self.hotX = hotX; self.hotY = hotY; self.width = width; self.height = height; self.png = png
    }

    func encode() -> Data { var w = ByteWriter(); w.u16(hotX); w.u16(hotY); w.u16(width); w.u16(height); w.bytes(png); return w.data }
    static func decode(_ data: Data) throws -> PointerShape {
        var r = ByteReader(data)
        let shape = PointerShape(hotX: try r.u16(), hotY: try r.u16(), width: try r.u16(), height: try r.u16(), png: Data(r.remaining))
        guard (1...1024).contains(shape.width), (1...1024).contains(shape.height), shape.hotX <= shape.width, shape.hotY <= shape.height,
              !shape.png.isEmpty, shape.png.count <= 512 * 1024 else { throw LinkError.tooLarge }
        return shape
    }
}

/// What a side can do, as bits. Bytes after the first four are for later and ignored.
/// New features add a bit here. The marks in `Hello` are frozen.
struct Capabilities: OptionSet, Equatable {
    var rawValue: UInt32
    static let compressedSound = Capabilities(rawValue: 1 << 0)
    static let viewSize = Capabilities(rawValue: 1 << 1)
    static let viewer = Capabilities(rawValue: 1 << 2)
    static let addresses = Capabilities(rawValue: 1 << 3)
    static let displays = Capabilities(rawValue: 1 << 4)
    static let quic = Capabilities(rawValue: 1 << 5)
    static let apps = Capabilities(rawValue: 1 << 6)
    static let focus = Capabilities(rawValue: 1 << 7)
    static let window = Capabilities(rawValue: 1 << 8)
    static let clips = Capabilities(rawValue: 1 << 9)
    static let files = Capabilities(rawValue: 1 << 10)
    static let microphone = Capabilities(rawValue: 1 << 11)
    static let precise = Capabilities(rawValue: 1 << 12)          // mouse movements and a pencil
    static let lockState = Capabilities(rawValue: 1 << 13)
    static let timing = Capabilities(rawValue: 1 << 14)
    static let menus = Capabilities(rawValue: 1 << 15)
    static let pictures = Capabilities(rawValue: 1 << 16)
    static let launcher = Capabilities(rawValue: 1 << 17)
    static let helperVersion = Capabilities(rawValue: 1 << 18)
    static let ping = Capabilities(rawValue: 1 << 19)
    /// A stream of their own for the clipboard and files, the microphone beside the sound, the proof bound to
    /// the QUIC session, and word back once the clipboard is set.
    static let quicStreams = Capabilities(rawValue: 1 << 20)
    /// A sent file can go to the front Finder window, or be opened.
    static let filePlaces = Capabilities(rawValue: 1 << 21)
    static let health = Capabilities(rawValue: 1 << 22)
    static let fileSearch = Capabilities(rawValue: 1 << 23)
    static let mine: Capabilities = [.fileSearch, .health, .filePlaces, .quicStreams, .ping, .helperVersion, .launcher, .pictures, .compressedSound, .viewSize, .viewer, .addresses, .displays, .quic, .apps, .focus, .window, .clips, .files, .microphone, .precise, .lockState, .timing, .menus]

    func encode() -> Data { var w = ByteWriter(); w.u32(rawValue); return w.data }
    static func decode(_ data: Data) throws -> Capabilities { var r = ByteReader(data); return Capabilities(rawValue: try r.u32()) }
}

struct Hello: Equatable {
    var version: UInt32
    var deviceName: String
    /// Said with a control character after the name, which older helpers already take out.
    var knowsSizes = true
    var knowsCover = true
    /// Sound and waking.
    var knowsExtras = true
    var knowsCapabilities = true
    /// Which of the device's windows this is, the first being 0. Nil from an older app, which has one.
    var window: Int? = nil
    private static let windowMark: UInt8 = 8, windows = 4
    // Older helpers look only at the last byte for sizes, so later marks go before it.
    private static let sizesMark: UInt8 = 2, coverMark: UInt8 = 3, extrasMark: UInt8 = 4, capabilitiesMark: UInt8 = 5

    func encode() -> Data {
        var w = ByteWriter()
        w.u32(version); w.bytes(Data(deviceName.utf8.prefix(124)))
        if let window, (0..<Self.windows).contains(window) { w.u8(Self.windowMark + UInt8(window)) }
        if knowsCapabilities { w.u8(Self.capabilitiesMark) }
        if knowsExtras { w.u8(Self.extrasMark) }
        if knowsCover { w.u8(Self.coverMark) }
        if knowsSizes { w.u8(Self.sizesMark) }
        return w.data
    }
    static func decode(_ data: Data) throws -> Hello {
        var r = ByteReader(data)
        let version = try r.u32()
        let marks = r.remaining.reversed().prefix { $0 < 32 }
        return Hello(version: version, deviceName: try cleanName(r.remaining), knowsSizes: r.remaining.last == sizesMark,
                     knowsCover: marks.contains(coverMark), knowsExtras: marks.contains(extrasMark), knowsCapabilities: marks.contains(capabilitiesMark),
                     window: marks.first { $0 >= windowMark && Int($0) < Int(windowMark) + windows }.map { Int($0 - windowMark) })
    }
}

/// A file found on the Mac by searching. `path` is relative to the user's home folder.
public struct FoundFile: Equatable, Sendable {
    public var path: String
    public var name: String
    public var size: UInt64
    public var modified: Date
    public init(path: String, name: String, size: UInt64, modified: Date) {
        self.path = path; self.name = name; self.size = size; self.modified = modified
    }
}

enum FoundFileWire {
    static let limit = 200
    static let maxPath = 1024
    static let maxName = 512

    static func encode(_ files: [FoundFile]) -> Data {
        var entries: [(path: Data, name: Data, size: UInt64, modified: UInt64)] = []
        for file in files where entries.count < limit {
            let path = Data(file.path.utf8), name = Data(file.name.utf8)
            guard !path.isEmpty, path.count <= maxPath, name.count <= maxName else { continue }
            entries.append((path, name, file.size, file.modified.timeIntervalSinceReferenceDate.bitPattern))
        }
        var w = ByteWriter()
        w.u16(UInt16(entries.count))
        for entry in entries {
            w.u16(UInt16(entry.path.count)); w.bytes(entry.path)
            w.u16(UInt16(entry.name.count)); w.bytes(entry.name)
            w.u64(entry.size)
            w.u64(entry.modified)
        }
        return w.data
    }

    static func decode(_ data: Data) throws -> [FoundFile] {
        var r = ByteReader(data)
        let count = Int(try r.u16())
        guard count <= limit else { throw LinkError.tooLarge }
        var files: [FoundFile] = []
        files.reserveCapacity(count)
        for _ in 0..<count {
            let pathLength = Int(try r.u16())
            guard (1...maxPath).contains(pathLength) else { throw LinkError.tooLarge }
            let path = cleanFileText(try r.bytes(pathLength))
            guard !path.isEmpty else { throw LinkError.unexpected }
            let nameLength = Int(try r.u16())
            guard nameLength <= maxName else { throw LinkError.tooLarge }
            let name = cleanFileText(try r.bytes(nameLength))
            let size = try r.u64()
            let interval = Double(bitPattern: try r.u64())
            guard interval.isFinite else { throw LinkError.unexpected }
            files.append(FoundFile(path: path, name: name, size: size, modified: Date(timeIntervalSinceReferenceDate: interval)))
        }
        return files
    }

    private static func cleanFileText(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self).filter { !$0.isNewline && $0.unicodeScalars.allSatisfy { $0.value >= 32 } }
    }
}

/// A name from the other side, for showing to a person. Control characters are taken out.
func cleanName(_ data: Data) throws -> String {
    guard data.count <= 128 else { throw LinkError.tooLarge }
    return String(decoding: data, as: UTF8.self).filter { !$0.isNewline && $0.unicodeScalars.allSatisfy { $0.value >= 32 } }
}

/// The frame size and the HEVC parameter sets a decoder needs before the first frame.
struct VideoConfig: Equatable {
    var width: UInt32, height: UInt32
    var nalHeaderLength: UInt8
    var parameterSets: [Data]

    func encode() -> Data {
        var w = ByteWriter()
        w.u32(width); w.u32(height); w.u8(nalHeaderLength); w.u8(UInt8(parameterSets.count))
        for set in parameterSets { w.u32(UInt32(set.count)); w.bytes(set) }
        return w.data
    }

    static func decode(_ data: Data) throws -> VideoConfig {
        var r = ByteReader(data)
        let width = try r.u32(), height = try r.u32(), nal = try r.u8(), count = try r.u8()
        guard (16...16384).contains(width), (16...16384).contains(height), [1, 2, 4].contains(nal), (1...8).contains(count) else { throw LinkError.unexpected }
        let sets = try (0..<count).map { _ in
            let length = Int(try r.u32())
            guard (1...4096).contains(length) else { throw LinkError.tooLarge }
            return Data(try r.bytes(length))
        }
        return VideoConfig(width: width, height: height, nalHeaderLength: nal, parameterSets: sets)
    }
}

// MARK: Connection

/// One paired iPad: an identity the Mac recognises and the secret both hold.
public struct PairedKey: Codable, Equatable, Sendable {
    public var id: Data
    public var secret: Data
    public init(id: Data, secret: Data) { self.id = id; self.secret = secret }
    public static func make() -> PairedKey {
        var generator = SystemRandomNumberGenerator()
        func random(_ n: Int) -> Data { Data((0..<n).map { _ in UInt8.random(in: 0...255, using: &generator) }) }
        return PairedKey(id: random(16), secret: random(32))
    }
    static let size = 48
    var packed: Data { id + secret }
    init(packed: Data) throws {
        guard packed.count == Self.size else { throw LinkError.unexpected }
        self.init(id: Data(packed.prefix(16)), secret: Data(packed.suffix(32)))
    }
}

/// TLS 1.2 with the paired secrets. ECDHE keeps recorded traffic unreadable even if a secret leaks later.
func linkParameters(keys: [PairedKey]) -> NWParameters {
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    tcp.enableKeepalive = true
    tcp.keepaliveIdle = 2
    tcp.keepaliveInterval = 1
    tcp.keepaliveCount = 3
    tcp.connectionTimeout = 5
    let tls = NWProtocolTLS.Options(), security = tls.securityProtocolOptions
    for key in keys {
        // As text, because TLS ends an identity at its first zero byte, and one random identity in sixteen has one.
        let name = Data(key.id.map { String(format: "%02x", $0) }.joined().utf8)
        let secret = key.secret.withUnsafeBytes { DispatchData(bytes: $0) }, id = name.withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(security, secret as __DispatchData, id as __DispatchData)
    }
    sec_protocol_options_append_tls_ciphersuite(security, tls_ciphersuite_t(rawValue: linkCipher)!)
    sec_protocol_options_set_min_tls_protocol_version(security, .TLSv12)
    sec_protocol_options_set_max_tls_protocol_version(security, .TLSv12)
    let parameters = NWParameters(tls: tls, tcp: tcp)
    parameters.serviceClass = .interactiveVideo
    return parameters
}

private let linkCipher: UInt16 = 0xCCAC      // ECDHE-PSK with ChaCha20-Poly1305

private func decodeHexID(_ hex: String) -> Data? {
    guard hex.count == 32 else { return nil }
    var out = Data(capacity: 16)
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
        out.append(byte)
        index = next
    }
    return out
}

extension NWConnection {
    /// True only when the one allowed cipher was really agreed.
    var isProperlyEncrypted: Bool {
        guard let tls = metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else { return false }
        return sec_protocol_metadata_get_negotiated_tls_ciphersuite(tls.securityProtocolMetadata).rawValue == linkCipher
    }

    /// Negotiated TLS PSK key identity when a single PSK is exposed in metadata; nil otherwise.
    var pairedKeyID: Data? {
        guard let tls = metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else { return nil }
        nonisolated(unsafe) var identities: [Data] = []
        sec_protocol_metadata_access_pre_shared_keys(tls.securityProtocolMetadata) { _, identity in
            if let data = (identity as Any) as? DispatchData {
                identities.append(Data(data))
            }
        }
        guard identities.count == 1, identities[0].count == 32 else { return nil }
        return decodeHexID(String(decoding: identities[0], as: UTF8.self))
    }

    /// Delivers whole messages on the connection's queue until it ends. `onEnd` runs once.
    func receiveFrames(limit: Int, onMessage: @escaping @Sendable (UInt8, Data) -> Void, onEnd: @escaping @Sendable () -> Void) {
        receive(minimumIncompleteLength: 5, maximumLength: 5) { [self] header, _, _, _ in
            guard let header, header.count == 5 else { onEnd(); return }
            let length = header.dropFirst().reduce(0) { $0 << 8 | Int($1) }
            guard length <= limit else { onEnd(); return }
            let type = header[header.startIndex]
            if length == 0 {
                onMessage(type, Data())
                receiveFrames(limit: limit, onMessage: onMessage, onEnd: onEnd)
                return
            }
            receive(minimumIncompleteLength: length, maximumLength: length) { [self] body, _, _, _ in
                guard let body, body.count == length else { onEnd(); return }
                onMessage(type, body)
                receiveFrames(limit: limit, onMessage: onMessage, onEnd: onEnd)
            }
        }
    }
}
