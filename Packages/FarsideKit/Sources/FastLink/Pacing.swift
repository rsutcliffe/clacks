import Foundation

/// Keeps delay from building up: at most `limit` frames are on their way, and a newer frame replaces a waiting one.
/// A frame counts until the iPad confirms it. Counting only until it left the socket, as TBDisplay does over a
/// Thunderbolt cable, would let the network's own buffers fill up on Wi-Fi without anyone noticing.
struct FramePacer<Frame> {
    /// Set from the link's own round trip: see `window`.
    var limit: Int
    private(set) var inFlight = 0
    private(set) var replaced = 0
    private var waiting: Frame?

    init(limit: Int = 2) { self.limit = limit }

    /// A distant Mac needs more frames on their way to keep the same rate: enough to cover one round trip, and one more.
    /// The shortest round trip seen is used, which queues do not lengthen.
    static func window(roundTripMs: Double, framesPerSecond: Int) -> Int {
        guard roundTripMs.isFinite, roundTripMs > 0 else { return 2 }
        return min(8, max(2, Int((roundTripMs * Double(framesPerSecond) / 1000).rounded(.up)) + 1))
    }

    /// Returns the frame if it may go now.
    mutating func offer(_ frame: Frame) -> Frame? {
        guard inFlight < limit else {
            if waiting != nil { replaced += 1 }
            waiting = frame
            return nil
        }
        inFlight += 1
        return frame
    }

    /// Call when a frame is confirmed or failed. Returns the waiting frame if there is one.
    mutating func finished() -> Frame? {
        inFlight = max(0, inFlight - 1)
        guard let next = waiting, inFlight < limit else { return nil }
        waiting = nil
        inFlight += 1
        return next
    }
}

/// Picks the video bitrate from how long frames take beyond the link's own round trip.
/// Slow frames cut it at once. It climbs again only after seconds that really used the link.
struct BitrateController {
    static let floor = 3_000_000
    let cap: Int
    private(set) var current: Int
    private var cleanSeconds = 0
    private(set) var bestRoundTrip = Double.infinity

    init(start: Int = 25_000_000, cap: Int = 80_000_000) { current = start; self.cap = cap }

    /// Feed one second of results. Returns a new bitrate when it should change.
    mutating func update(averageMs: Double, fastestMs: Double, frames: Int, sentBitsPerSecond: Double) -> Int? {
        guard frames > 0 else { return nil }
        bestRoundTrip = min(bestRoundTrip * 1.02, fastestMs)       // drifts up slowly, so a changed network is noticed
        let queueing = averageMs - bestRoundTrip
        if queueing > 40 {
            cleanSeconds = 0
            let next = max(Self.floor, current * 7 / 10)
            guard next != current else { return nil }
            current = next
            return next
        }
        if queueing >= 15 { cleanSeconds = 0; return nil }
        guard sentBitsPerSecond >= Double(current) * 0.5 else { return nil }     // a quiet screen proves nothing
        cleanSeconds += 1
        guard cleanSeconds >= 3, current < cap else { return nil }
        cleanSeconds = 0
        current = min(cap, current * 115 / 100)
        return current
    }
}

/// Captures a smaller picture when the link stays too slow for a sharp full one, and the full one again once it
/// has stayed fast. Slow to move either way, because each change is a new keyframe.
struct SizeController {
    private static let steps = [1.0, 0.75, 0.5]
    private var step = 0, slow = 0, fast = 0

    /// Feed one second's bitrate. Returns the new fraction of full width and height when it changes.
    mutating func update(bitrate: Int, cap: Int) -> Double? {
        slow = bitrate <= 2 * BitrateController.floor ? slow + 1 : 0
        fast = bitrate >= min(4 * BitrateController.floor, cap) ? fast + 1 : 0
        if slow >= 5, step < Self.steps.count - 1 { step += 1 } else if fast >= 10, step > 0 { step -= 1 } else { return nil }
        slow = 0
        fast = 0
        return Self.steps[step]
    }
}

/// Timings for one stage, summarised for the log and the statistics line.
public struct LatencyStats: Sendable {
    private var samples: [Double] = []
    public init() {}
    public var count: Int { samples.count }
    public mutating func add(_ ms: Double) { samples.append(ms) }
    public mutating func reset() { samples.removeAll(keepingCapacity: true) }
    public var average: Double { samples.isEmpty ? 0 : samples.reduce(0, +) / Double(samples.count) }
    public var fastest: Double { samples.min() ?? 0 }
    public func percentile(_ p: Double) -> Double {
        guard !samples.isEmpty else { return 0 }
        let sorted = samples.sorted()
        return sorted[min(sorted.count - 1, max(0, Int((p * Double(sorted.count)).rounded(.up)) - 1))]
    }
    public func summary(_ label: String) -> String {
        samples.isEmpty ? "\(label): none"
            : String(format: "\(label): average %.1f ms, p95 %.1f ms, longest %.1f ms (%d)", average, percentile(0.95), samples.max()!, count)
    }
}

/// Frames waiting to be drawn, one for each screen refresh. A limit of one shows the newest at once.
/// Two holds a frame back for a refresh when they arrive bunched, which evens out movement.
public struct FrameQueue<Frame> {
    public var limit = 1
    private var waiting: [Frame] = []
    /// Frames that were never shown, since the last reset.
    public private(set) var skipped = 0
    public init() {}
    public var isEmpty: Bool { waiting.isEmpty }

    public mutating func push(_ frame: Frame) {
        waiting.append(frame)
        while waiting.count > max(limit, 1) { waiting.removeFirst(); skipped += 1 }
    }
    public mutating func pop() -> Frame? { waiting.isEmpty ? nil : waiting.removeFirst() }
    public mutating func clear() { waiting = [] }
    public mutating func resetSkipped() { skipped = 0 }
}

/// How evenly frames reach the screen, from the times they were shown.
public struct FrameTiming {
    private var last: Double?
    private var gaps: [Double] = []
    public init() {}

    public mutating func shown(at time: Double) {
        if let last, time > last { gaps.append(time - last) }
        last = time
    }

    /// Frames shown since the last call, and how often one was late: held half as long again as is usual.
    /// A pause of a tenth of a second or more is a still screen, not a late frame.
    public mutating func take() -> (shown: Int, stutters: Int) {
        defer { gaps = [] }
        let moving = gaps.filter { $0 < 0.1 }.sorted()
        guard !moving.isEmpty else { return (gaps.count, 0) }
        let usual = moving[moving.count / 2]
        return (gaps.count, moving.count { $0 > usual * 1.5 })
    }
}
