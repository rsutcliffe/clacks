import FastLink
import Foundation
import RFB

/// Changes the size of a Mac's main display over SSH, with nothing installed: macOS's own scripting calls the display functions.
/// The change lasts only as long as the script, so closing this, or losing the connection, puts the Mac's own size back.
public actor ScreenSizer {
    public private(set) var sizes: ScreenSizes
    /// The app filling the whole screen over everything else when this was opened.
    public private(set) var coveredBy: String?
    private let stream: any ByteTransport
    private var buffered = Data()
    private var beat: Task<Void, Never>?

    public static func open(_ tunnel: SSHTunnel) async throws -> ScreenSizer { try await open(tunnel, command: command) }

    static func open(_ tunnel: SSHTunnel, command: String) async throws -> ScreenSizer {
        let stream = try await tunnel.converse(command)
        do { return try await withDeadline(stream) { try await ScreenSizer(stream) } } catch { stream.close(); throw TunnelError.sizesRefused }
    }

    private init(_ stream: any ByteTransport) async throws {
        self.stream = stream
        sizes = ScreenSizes(own: ScreenSize(width: 0, height: 0, pixelWidth: 0), now: ScreenSize(width: 0, height: 0, pixelWidth: 0), all: [])
        var own: ScreenSize?, all: [ScreenSize] = []
        reading: while true {
            let line = try await line().split(separator: " ").map(String.init)
            switch line.first {
            case "own": own = Self.size(line)
            case "size": if all.count < 512, let size = Self.size(line) { all.append(size) }
            case "cover": coveredBy = String(line.dropFirst().joined(separator: " ").prefix(60))
            case "ready": break reading
            default: throw TunnelError.sizesRefused
            }
        }
        guard let own, !all.isEmpty else { throw TunnelError.sizesRefused }
        sizes = ScreenSizes(own: own, now: own, all: all)
        // The script ends itself after 20 seconds of silence, which is how it notices a lost network.
        beat = Task { while (try? await Task.sleep(for: .seconds(5))) != nil { stream.write(Data("\n".utf8), completion: {}) } }
    }

    public func use(_ size: ScreenSize) async throws -> ScreenSizes {
        stream.write(Data("\(size.width) \(size.height) \(size.pixelWidth)\n".utf8), completion: {})
        let answer = try await Self.withDeadline(stream) { try await self.line() }.split(separator: " ").map(String.init)
        guard answer.first == "now", let now = Self.size(answer) else { throw TunnelError.sizesRefused }
        sizes.now = now
        return sizes
    }

    public nonisolated func close() { stream.close() }
    deinit { beat?.cancel(); stream.close() }

    private static func size(_ words: [String]) -> ScreenSize? {
        let n = words.dropFirst().compactMap { Int($0) }
        guard n.count == 3, n.allSatisfy({ (1...32_768).contains($0) }) else { return nil }
        return ScreenSize(width: n[0], height: n[1], pixelWidth: n[2])
    }

    private func line() async throws -> String {
        while true {
            if let end = buffered.firstIndex(of: 10) {
                defer { buffered = Data(buffered[(end + 1)...]) }
                return String(decoding: buffered[..<end], as: UTF8.self)
            }
            guard buffered.count < 65_536 else { throw TunnelError.sizesRefused }
            buffered.append(try await stream.read())
        }
    }

    private static func withDeadline<T: Sendable>(_ stream: any ByteTransport, _ body: @Sendable () async throws -> T) async throws -> T {
        let timeout = Task { try await Task.sleep(for: .seconds(10)); stream.close() }
        defer { timeout.cancel() }
        return try await body()
    }

    // MARK: The script

    /// One line, with no single quotes, backslashes or exclamation marks, so any login shell passes it on unchanged.
    /// An earlier visit that was cut off is ended first. Otherwise its return to the own size would undo this one.
    static let command = "/bin/bash -c '" + shell + "' '" + script.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ") + "'"
    private static let shell = #"/usr/bin/pkill -U $UID -f "^/usr/bin/osascript.*farsideScreenSize" && sleep 1; while IFS= read -r -t 20 l; do echo "$l"; done | /usr/bin/osascript -l JavaScript -e "$0""#
    private static let script = """
    var farsideScreenSize = 1;
    ObjC.import("CoreGraphics"); ObjC.import("Foundation");
    [["CGDisplayCopyAllDisplayModes", "id", ["unsigned int", "id"]], ["CGDisplayCopyDisplayMode", "id", ["unsigned int"]],
    ["CGDisplaySetDisplayMode", "int", ["unsigned int", "id", "id"]], ["CGDisplayModeIsUsableForDesktopGUI", "bool", ["id"]],
    ["CGDisplayModeGetWidth", "unsigned long", ["id"]], ["CGDisplayModeGetHeight", "unsigned long", ["id"]],
    ["CGDisplayModeGetPixelWidth", "unsigned long", ["id"]], ["CGDisplayModeGetRefreshRate", "double", ["id"]]]
    .forEach(function (f) { ObjC.bindFunction(f[0], [f[1], f[2]]); });
    var newline = String.fromCharCode(10);
    function say(s) { $.NSFileHandle.fileHandleWithStandardOutput.writeData($(s + newline).dataUsingEncoding(4)); }
    function text(m) { return $.CGDisplayModeGetWidth(m) + " " + $.CGDisplayModeGetHeight(m) + " " + $.CGDisplayModeGetPixelWidth(m); }
    var d = $.CGMainDisplayID(), own = $.CGDisplayCopyDisplayMode(d), rate = $.CGDisplayModeGetRefreshRate(own), modes = {};
    function far(m) { return Math.abs($.CGDisplayModeGetRefreshRate(m) - rate); }
    var all = $.CGDisplayCopyAllDisplayModes(d, $.NSDictionary.dictionaryWithObjectForKey($.NSNumber.numberWithBool(true), $("kCGDisplayResolution")));
    for (var i = 0; i < all.count; i++) {
    var m = all.objectAtIndex(i), k = text(m);
    if ($.CGDisplayModeIsUsableForDesktopGUI(m) && (modes[k] === undefined || far(m) < far(modes[k]))) { modes[k] = m; }
    }
    modes[text(own)] = own;
    say("own " + text(own));
    Object.keys(modes).forEach(function (k) { say("size " + k); });
    try {
    ObjC.bindFunction("CGWindowListCopyWindowInfo", ["id", ["unsigned int", "unsigned int"]]);
    var b = $.CGDisplayBounds(d), system = ["Window Server", "loginwindow", "ScreenSaverEngine"];
    var cover = ObjC.deepUnwrap($.CGWindowListCopyWindowInfo(1, 0)).filter(function (w) {
    var r = w.kCGWindowBounds;
    return w.kCGWindowLayer >= 1000 && w.kCGWindowAlpha >= 0.99 && system.indexOf(w.kCGWindowOwnerName) < 0 &&
    r.X <= b.origin.x && r.Y <= b.origin.y && r.X + r.Width >= b.origin.x + b.size.width && r.Y + r.Height >= b.origin.y + b.size.height;
    })[0];
    if (cover) { say("cover " + cover.kCGWindowOwnerName); }
    } catch (e) {}
    say("ready");
    for (var rest = "", data; (data = $.NSFileHandle.fileHandleWithStandardInput.availableData).length > 0;) {
    rest += ObjC.unwrap($.NSString.alloc.initWithDataEncoding(data, 4)) || "";
    var lines = rest.split(newline); rest = lines.pop();
    lines.forEach(function (k) {
    if (k.length == 0) { return; }
    var e = modes[k] === undefined ? -1 : $.CGDisplaySetDisplayMode(d, modes[k], $());
    say(e == 0 ? "now " + text($.CGDisplayCopyDisplayMode(d)) : "failed " + e);
    });
    }
    """
}
