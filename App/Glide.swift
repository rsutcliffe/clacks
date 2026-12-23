import CoreGraphics
import Foundation

/// What a flick leaves behind: the same slowing down as every other list on this device.
struct Glide {
    private(set) var velocity: CGPoint

    /// Nil when the finger had all but stopped.
    init?(_ velocity: CGPoint) {
        guard hypot(velocity.x, velocity.y) > 120 else { return nil }
        self.velocity = velocity
    }

    /// How far to move for this much time, or nil once it has come to rest.
    mutating func step(_ seconds: Double) -> CGPoint? {
        guard hypot(velocity.x, velocity.y) > 15 else { return nil }
        let d = CGPoint(x: velocity.x * seconds, y: velocity.y * seconds), keep = pow(0.998, seconds * 1000)
        velocity = CGPoint(x: velocity.x * keep, y: velocity.y * keep)
        return d
    }
}
