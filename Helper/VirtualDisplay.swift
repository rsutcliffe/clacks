import CoreGraphics
import FastLink
import Foundation

/// A screen that exists only in software, shaped like the iPad. While someone is viewing, the Mac's own screens
/// mirror it, so windows move to it and come back by themselves. macOS does not remove it while the helper runs,
/// so between visits it mirrors the main screen, where nothing can get lost on it. All of this is undone if the helper stops.
final class VirtualDisplay {
    private let screen: CGVirtualDisplay
    var id: CGDirectDisplayID { screen.displayID }

    /// Every class and method used here that Apple does not publish.
    private static let needed = [
        "CGVirtualDisplayMode": ["initWithWidth:height:refreshRate:"],
        "CGVirtualDisplaySettings": ["setModes:", "setHiDPI:"],
        "CGVirtualDisplayDescriptor": ["setQueue:", "setName:", "setMaxPixelsWide:", "setMaxPixelsHigh:", "setSizeInMillimeters:",
                                       "setSerialNum:", "setProductID:", "setVendorID:"],
        "CGVirtualDisplay": ["displayID", "initWithDescriptor:", "applySettings:"],
    ]

    /// The first of them that this version of macOS does not have, nil when all are there.
    static var missing: String? {
        for (name, methods) in needed.sorted(by: { $0.key < $1.key }) {
            guard let type = NSClassFromString(name) else { return name }
            if let method = methods.first(where: { !type.instancesRespond(to: NSSelectorFromString($0)) }) { return "\(name) \(method)" }
        }
        return nil
    }

    /// `--check-display`, to run on each macOS beta. `--names-only` looks without making a screen.
    static func check(makingOne: Bool) -> Never {
        func end(_ text: String, _ code: Int32) -> Never { print(text); exit(code) }
        if let missing { end("This version of macOS no longer has \(missing). The iPad-shaped screen will not work.", 1) }
        guard makingOne else { end("The display classes and methods are all present.", 0) }
        guard let display = VirtualDisplay(), display.shape(FittedScreen.sizes(width: 1194, height: 834)) else {
            end("The classes are present, but macOS would not make a screen.", 1)
        }
        for _ in 0..<50 where !online().contains(display.id) { RunLoop.main.run(until: .now + 0.1) }
        guard online().contains(display.id) else { end("A screen was made, but it never appeared.", 1) }
        let size = (width: 1194, height: 834)
        guard display.shape([size], rate: 120), display.extend(preferred: size) else { end("A screen was made, but could not be put beside the main one.", 1) }
        RunLoop.main.run(until: .now + 1)
        let rate = CGDisplayCopyDisplayMode(display.id)?.refreshRate ?? 0
        end("A screen was made and put beside the main one, at \(CGDisplayBounds(display.id)), \(Int(rate)) Hz. It goes away as this command ends.", 0)
    }

    init?(serial: UInt32 = 1, name: String? = nil) {
        guard Self.missing == nil else { return nil }
        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.queue = .main
        descriptor.name = name ?? (serial == 1 ? "Clacks" : "Clacks \(serial)")
        descriptor.maxPixelsWide = 4096
        descriptor.maxPixelsHigh = 4096
        descriptor.sizeInMillimeters = CGSize(width: 272, height: 190)      // about the density of a laptop screen, so macOS treats it as sharp
        descriptor.vendorID = 0xF5D; descriptor.productID = 0x1; descriptor.serialNum = serial
        guard let screen = CGVirtualDisplay(descriptor: descriptor) else { return nil }
        self.screen = screen
    }

    /// `sizes` are in points, the first one preferred. Each has twice as many pixels.
    func shape(_ sizes: [(width: Int, height: Int)], rate: Int = 60) -> Bool {
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = 1
        let rates = rate > 60 ? [120.0, 60.0] : [60.0]
        settings.modes = rates.flatMap { rate in sizes.map { CGVirtualDisplayMode(width: UInt($0.width), height: UInt($0.height), refreshRate: rate) } }
        return screen.apply(settings)
    }

    /// Picks the preferred size and puts the Mac's own screens onto this one. False until macOS has noticed it.
    func takeOver(preferred: (width: Int, height: Int)) -> Bool {
        let others = Self.online().filter { $0 != id }
        guard let mode = unmirrored(preferred) else { return false }
        return configure { config in
            CGConfigureDisplayWithDisplayMode(config, id, mode, nil)
            for other in others { CGConfigureDisplayMirrorOfDisplay(config, other, id) }
        }
    }

    /// Picks the preferred size and puts this screen to the right of active displays, as one screen more.
    func extend(preferred: (width: Int, height: Int), beside originX: Int32? = nil) -> Bool {
        guard let mode = unmirrored(preferred) else { return false }
        let main = CGDisplayBounds(CGMainDisplayID())
        let x = originX ?? Self.rightmostX(excluding: [id])
        return configure { config in
            CGConfigureDisplayWithDisplayMode(config, id, mode, nil)
            CGConfigureDisplayOrigin(config, id, x, Int32(main.minY))
        }
    }

    /// Rightmost `maxX` of all currently active non-parked displays, excluding `excluded`.
    static func rightmostX(excluding excluded: Set<CGDirectDisplayID> = []) -> Int32 {
        let active = online().filter { !excluded.contains($0) && CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
        guard let maxX = active.map({ CGDisplayBounds($0).maxX }).max() else { return 0 }
        return Int32(maxX)
    }

    /// This screen on its own, and its quickest mode of that size. Nil until macOS has noticed it.
    private func unmirrored(_ preferred: (width: Int, height: Int)) -> CGDisplayMode? {
        guard Self.online().contains(id) else { return nil }
        // Asking to unmirror a screen that is not mirrored is an error, so only when it is.
        if CGDisplayMirrorsDisplay(id) != kCGNullDirectDisplay, !configure({ CGConfigureDisplayMirrorOfDisplay($0, id, kCGNullDirectDisplay) }) { return nil }
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let modes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []
        return modes.filter { $0.width == preferred.width && $0.height == preferred.height && $0.pixelWidth == preferred.width * 2 }
            .max { $0.refreshRate < $1.refreshRate }
    }

    /// Gives the Mac's screens back and tucks this one behind the main one.
    func park(avoiding virtualIDs: Set<CGDirectDisplayID> = []) {
        let mirroringMe = Self.online().filter { $0 != id && CGDisplayMirrorsDisplay($0) == id }
        if !mirroringMe.isEmpty {
            _ = configure { config in for other in mirroringMe { CGConfigureDisplayMirrorOfDisplay(config, other, kCGNullDirectDisplay) } }
        }
        let candidates = Self.online().filter { $0 != id && !virtualIDs.contains($0) && CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
        if let main = candidates.first(where: { CGDisplayIsBuiltin($0) != 0 }) ?? candidates.first {
            _ = configure { CGConfigureDisplayMirrorOfDisplay($0, id, main) }
        }
    }

    static func online() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &count)
        return Array(ids.prefix(Int(count)))
    }

    private func configure(_ change: (CGDisplayConfigRef) -> Void) -> Bool {
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        change(config)
        return CGCompleteDisplayConfiguration(config, .forAppOnly) == .success       // undone when this program ends
    }
}

/// Makes the Mac's own screens black while someone is viewing, so people nearby cannot watch.
/// What is sent to the iPad is not affected. macOS puts the colours back if the helper stops.
enum Curtain {
    static func close(_ displays: [CGDirectDisplayID]) {
        for display in displays { CGSetDisplayTransferByFormula(display, 0, 0, 1, 0, 0, 1, 0, 0, 1) }
    }
    static func open() { CGDisplayRestoreColorSyncSettings() }
}
