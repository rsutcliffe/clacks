import CoreGraphics
import Foundation

/// A screen that exists only in software, shaped like the iPad. While someone is viewing, the Mac's own screens
/// mirror it, so windows move to it and come back by themselves. macOS does not remove it while the helper runs,
/// so between visits it mirrors the main screen, where nothing can get lost on it. All of this is undone if the helper stops.
final class VirtualDisplay {
    private let screen: CGVirtualDisplay
    var id: CGDirectDisplayID { screen.displayID }

    init?() {
        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.queue = .main
        descriptor.name = "Farside"
        descriptor.maxPixelsWide = 4096
        descriptor.maxPixelsHigh = 4096
        descriptor.sizeInMillimeters = CGSize(width: 272, height: 190)      // about the density of a laptop screen, so macOS treats it as sharp
        descriptor.vendorID = 0xF5D; descriptor.productID = 0x1; descriptor.serialNum = 1
        guard let screen = CGVirtualDisplay(descriptor: descriptor) else { return nil }
        self.screen = screen
    }

    /// `sizes` are in points, the first one preferred. Each has twice as many pixels.
    func shape(_ sizes: [(width: Int, height: Int)]) -> Bool {
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = 1
        settings.modes = sizes.map { CGVirtualDisplayMode(width: UInt($0.width), height: UInt($0.height), refreshRate: 60) }
        return screen.apply(settings)
    }

    /// Picks the preferred size and puts the Mac's own screens onto this one. False until macOS has noticed it.
    func takeOver(preferred: (width: Int, height: Int)) -> Bool {
        let others = Self.online().filter { $0 != id }
        guard Self.online().contains(id) else { return false }
        // Asking to unmirror a screen that is not mirrored is an error, so only when it is.
        if CGDisplayMirrorsDisplay(id) != kCGNullDirectDisplay, !configure({ CGConfigureDisplayMirrorOfDisplay($0, id, kCGNullDirectDisplay) }) { return false }
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let modes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []
        guard let mode = modes.first(where: { $0.width == preferred.width && $0.height == preferred.height && $0.pixelWidth == preferred.width * 2 }) else { return false }
        return configure { config in
            CGConfigureDisplayWithDisplayMode(config, id, mode, nil)
            for other in others { CGConfigureDisplayMirrorOfDisplay(config, other, id) }
        }
    }

    /// Gives the Mac's screens back and tucks this one behind the main one.
    func park() {
        let others = Self.online().filter { $0 != id }
        _ = configure { config in for other in others { CGConfigureDisplayMirrorOfDisplay(config, other, kCGNullDirectDisplay) } }
        if let main = others.first(where: { CGDisplayIsBuiltin($0) != 0 }) ?? others.first {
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
