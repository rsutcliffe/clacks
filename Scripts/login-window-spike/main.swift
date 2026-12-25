// A one-off test: can a program started at the login window see it and move the pointer? See spike.sh.
import AppKit
import ScreenCaptureKit

func say(_ line: String) { print("\(Date.now.formatted(.iso8601)) \(line)"); fflush(stdout) }

_ = NSApplication.shared                    // joins the window server
try? await Task.sleep(for: .seconds(8))     // the login window is still being drawn when agents start
say("user id \(getuid()), screen recording \(CGPreflightScreenCaptureAccess()), accessibility \(AXIsProcessTrusted())")

do {
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    say("displays \(content.displays.count), windows \(content.windows.count)")
    if let display = content.displays.first {
        let shot = SCStreamConfiguration()
        shot.width = 640; shot.height = 400
        let image: CGImage = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display, excludingWindows: []), configuration: shot)
        let picture = NSBitmapImageRep(cgImage: image)
        var colours: Set<String> = []
        for x in stride(from: 0, to: image.width, by: 16) {
            for y in stride(from: 0, to: image.height, by: 16) { colours.insert(picture.colorAt(x: x, y: y)?.description ?? "") }
        }
        // One colour means a blank picture, whatever the call said.
        say("captured \(image.width) by \(image.height), \(colours.count) colours")
    }
} catch {
    say("capture failed: \(error)")
}

let target = CGPoint(x: 40, y: 200)         // empty space beside the login window's controls
for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: target, mouseButton: .left)?.post(tap: .cghidEventTap)
    try? await Task.sleep(for: .milliseconds(100))
}
let now = CGEvent(source: nil)?.location ?? .zero
say("pointer asked to \(Int(target.x)),\(Int(target.y)), now at \(Int(now.x)),\(Int(now.y))")
say("done")
