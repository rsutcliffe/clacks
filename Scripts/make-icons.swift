// Draws both app icons. Run from the repository folder:  swift Scripts/make-icons.swift
import AppKit

/// A clacks tower in a brass frame. The artwork is Art/icon.png, a square with a transparent surround.
let artwork = NSImage(contentsOfFile: "Art/icon.png")!.cgImage(forProposedRect: nil, context: nil, hints: nil)!

/// The iPad's icon may not be transparent, so it sits on night blue. The Mac's keeps the artwork's own shape.
func draw(_ size: Int, inset: CGFloat, backed: Bool) -> CGImage {
    let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: backed ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .high
    let all = CGRect(x: 0, y: 0, width: size, height: size)
    if backed { c.setFillColor(red: 0.07, green: 0.12, blue: 0.15, alpha: 1); c.fill(all) }
    c.draw(artwork, in: all.insetBy(dx: CGFloat(size) * inset, dy: CGFloat(size) * inset))
    return c.makeImage()!
}
func write(_ image: CGImage, _ path: String) throws { try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: URL(filePath: path)) }

let phone = "App/Assets.xcassets/AppIcon.appiconset", mac = "Helper/Assets.xcassets/AppIcon.appiconset"
for folder in [phone, mac] { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true) }
let info = "\"info\":{\"author\":\"xcode\",\"version\":1}"
try write(draw(1024, inset: 0.035, backed: true), "\(phone)/icon.png")
try "{\"images\":[{\"filename\":\"icon.png\",\"idiom\":\"universal\",\"platform\":\"ios\",\"size\":\"1024x1024\"}],\(info)}\n".write(toFile: "\(phone)/Contents.json", atomically: true, encoding: .utf8)
var images: [String] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        try write(draw(points * scale, inset: 0.07, backed: false), "\(mac)/icon_\(points)@\(scale)x.png")
        images.append("{\"filename\":\"icon_\(points)@\(scale)x.png\",\"idiom\":\"mac\",\"scale\":\"\(scale)x\",\"size\":\"\(points)x\(points)\"}")
    }
}
try "{\"images\":[\(images.joined(separator: ","))],\(info)}\n".write(toFile: "\(mac)/Contents.json", atomically: true, encoding: .utf8)

// Vision Pro's icon is a stack of layers: the artwork behind, and an empty one in front that gives it depth.
let stack = "App/Assets.xcassets/AppIconVision.solidimagestack"
let empty = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
for (layer, picture) in [("Front", empty), ("Back", draw(1024, inset: 0.035, backed: true))] {
    let folder = "\(stack)/\(layer).solidimagestacklayer"
    try FileManager.default.createDirectory(atPath: "\(folder)/Content.imageset", withIntermediateDirectories: true)
    try "{\(info)}\n".write(toFile: "\(folder)/Contents.json", atomically: true, encoding: .utf8)
    try write(picture, "\(folder)/Content.imageset/icon.png")
    try "{\"images\":[{\"filename\":\"icon.png\",\"idiom\":\"vision\",\"scale\":\"2x\"}],\(info)}\n".write(toFile: "\(folder)/Content.imageset/Contents.json", atomically: true, encoding: .utf8)
}
try "{\(info),\"layers\":[{\"filename\":\"Front.solidimagestacklayer\"},{\"filename\":\"Back.solidimagestacklayer\"}]}\n".write(toFile: "\(stack)/Contents.json", atomically: true, encoding: .utf8)
