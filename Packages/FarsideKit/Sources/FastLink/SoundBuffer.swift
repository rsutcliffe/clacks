import Foundation
import Synchronization

/// The Mac's sound, between the network and the speaker: 48 kHz, two channels, 16-bit.
/// One thread adds and one reads. The reader is the audio thread, so it takes no lock and no memory.
public final class SoundBuffer: @unchecked Sendable {
    public static let rate = 48_000.0
    private static let capacity = 48_000, cushion = 3_840, limit = 12_000, fade = 96      // frames: 1 s, 80 ms, 250 ms, 2 ms
    private let ring = UnsafeMutableBufferPointer<Int16>.allocate(capacity: capacity * 2)
    private let written = Atomic<Int>(0), taken = Atomic<Int>(0)      // frames, ever
    private var playing = false, faded = 0                            // the reader's own

    public init() { ring.initialize(repeating: 0) }
    deinit { ring.deallocate() }

    public var queuedFrames: Int { written.load(ordering: .acquiring) - taken.load(ordering: .acquiring) }

    /// Interleaved little-endian samples. What does not fit is dropped.
    public func add(_ data: Data) {
        let start = written.load(ordering: .relaxed)
        let count = min(data.count / 4, Self.capacity - (start - taken.load(ordering: .acquiring)))
        guard count > 0 else { return }
        data.withUnsafeBytes { bytes in
            for i in 0..<count {
                let at = (start + i) % Self.capacity * 2
                ring[at] = Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: i * 4, as: Int16.self))
                ring[at + 1] = Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: i * 4 + 2, as: Int16.self))
            }
        }
        written.store(start + count, ordering: .releasing)
    }

    public func read(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        var from = taken.load(ordering: .relaxed)
        let end = written.load(ordering: .acquiring)
        if end - from > Self.limit { from = end - Self.cushion; faded = 0 }      // too far behind, so skips forward
        if !playing, end - from >= Self.cushion { playing = true; faded = 0 }
        let ready = playing ? min(frames, end - from) : 0
        let short = ready < frames
        for i in 0..<ready {
            var gain = Float(min(faded, Self.fade)) / Float(Self.fade)
            if short { gain = min(gain, Float(ready - 1 - i) / Float(Self.fade)) }
            faded += 1
            let at = (from + i) % Self.capacity * 2
            left[i] = Float(ring[at]) / 32_768 * gain
            right[i] = Float(ring[at + 1]) / 32_768 * gain
        }
        for i in ready..<frames { left[i] = 0; right[i] = 0 }
        if playing, short { playing = false }      // ran dry, so builds the cushion again
        taken.store(from + ready, ordering: .releasing)
    }
}
