// Draws both app icons. Run from the repository folder:  swift Scripts/make-icons.swift
import AppKit

func colour(_ hex: Int) -> CGColor { CGColor(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1) }

/// A lit planet seen past the dark one in front of it: the far side.
func draw(_ size: Int, inset: CGFloat) -> CGImage {
    let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: inset > 0 ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)!
    let full = CGFloat(size)
    c.translateBy(x: full * inset, y: full * inset)
    c.scaleBy(x: full * (1 - 2 * inset) / 1024, y: full * (1 - 2 * inset) / 1024)
    let square = CGRect(x: 0, y: 0, width: 1024, height: 1024)
    if inset > 0 { c.addPath(CGPath(roundedRect: square, cornerWidth: 230, cornerHeight: 230, transform: nil)); c.clip() }
    c.setFillColor(colour(0x14161B)); c.fill(square)
    c.setFillColor(colour(0xFF6B57)); c.fillEllipse(in: CGRect(x: 252, y: 292, width: 520, height: 520))
    c.setFillColor(colour(0x14161B)); c.fillEllipse(in: CGRect(x: 152, y: 192, width: 520, height: 520))
    c.setFillColor(colour(0xF4F1EC))
    c.addLines(between: [CGPoint(x: 330, y: 560), CGPoint(x: 330, y: 250), CGPoint(x: 408, y: 322), CGPoint(x: 548, y: 342)])
    c.closePath(); c.fillPath()
    return c.makeImage()!
}
func write(_ image: CGImage, _ path: String) throws { try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: URL(filePath: path)) }

let phone = "App/Assets.xcassets/AppIcon.appiconset", mac = "Helper/Assets.xcassets/AppIcon.appiconset"
for folder in [phone, mac] { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true) }
let info = "\"info\":{\"author\":\"xcode\",\"version\":1}"
try write(draw(1024, inset: 0), "\(phone)/icon.png")
try "{\"images\":[{\"filename\":\"icon.png\",\"idiom\":\"universal\",\"platform\":\"ios\",\"size\":\"1024x1024\"}],\(info)}\n".write(toFile: "\(phone)/Contents.json", atomically: true, encoding: .utf8)
var images: [String] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        try write(draw(points * scale, inset: 0.098), "\(mac)/icon_\(points)@\(scale)x.png")
        images.append("{\"filename\":\"icon_\(points)@\(scale)x.png\",\"idiom\":\"mac\",\"scale\":\"\(scale)x\",\"size\":\"\(points)x\(points)\"}")
    }
}
try "{\"images\":[\(images.joined(separator: ","))],\(info)}\n".write(toFile: "\(mac)/Contents.json", atomically: true, encoding: .utf8)
