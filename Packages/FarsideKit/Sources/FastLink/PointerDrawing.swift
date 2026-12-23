import CoreGraphics
import Foundation

/// The pointer as drawn, before it is made into a PNG, so that an unchanged one costs no encoding.
public struct PointerDrawing: Equatable, Sendable {
    let pixels: Data
    let width: Int, height: Int
    public let hotX: Int, hotY: Int
    public init?(_ image: CGImage, hotX: Int, hotY: Int) {
        guard let data = image.dataProvider?.data else { return nil }
        pixels = data as Data
        width = image.width; height = image.height
        self.hotX = hotX; self.hotY = hotY
    }
}
