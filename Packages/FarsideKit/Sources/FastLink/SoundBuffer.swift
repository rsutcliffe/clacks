import Foundation

/// The Mac's sound, between the network and the speaker: 48 kHz, two channels, 16-bit.
public final class SoundBuffer: @unchecked Sendable {
    public static let rate = 48_000.0
    private let lock = NSLock()
    private var samples: [Int16] = []
    private var playing = false
    private let cushion = 3_840 * 2, limit = 12_000 * 2      // 80 ms before it starts, never more than 250 ms behind

    public init() {}

    public var queuedFrames: Int { lock.withLock { samples.count / 2 } }

    /// Interleaved little-endian samples.
    public func add(_ data: Data) {
        let bytes = [UInt8](data.prefix(data.count / 4 * 4))
        lock.withLock {
            for i in stride(from: 0, to: bytes.count, by: 2) { samples.append(Int16(bitPattern: UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8)) }
            if samples.count > limit { samples.removeFirst(samples.count - cushion) }      // skips forward
        }
    }

    public func read(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        lock.withLock {
            if !playing, samples.count >= cushion { playing = true }
            let ready = playing ? min(frames, samples.count / 2) : 0
            for i in 0..<ready { left[i] = Float(samples[i * 2]) / 32_768; right[i] = Float(samples[i * 2 + 1]) / 32_768 }
            for i in ready..<frames { left[i] = 0; right[i] = 0 }
            samples.removeFirst(ready * 2)
            if playing, ready < frames { playing = false }      // ran dry, so build the cushion again
        }
    }
}
