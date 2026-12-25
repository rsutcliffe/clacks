import Observation

/// The figures on the connection stats card. Most change every second.
@MainActor @Observable final class ConnectionFigures {
    /// Pictures drawn in the last second. Nil while nothing on the Mac is changing.
    var framesPerSecond: Int?
    var bytesPerSecond: Int?
    var roundTrip: Int?
    /// Milliseconds from capture on the Mac to a frame arriving, and from arriving to the screen.
    var macDelay: Int?
    var deviceDelay: Int?
    /// Frames that reached the screen, that were never shown, and that were late.
    var shownPerSecond: Int?
    var skippedPerSecond: Int?
    var stuttersPerSecond: Int?

    func clear() {
        framesPerSecond = nil; bytesPerSecond = nil; roundTrip = nil; macDelay = nil; deviceDelay = nil
        shownPerSecond = nil; skippedPerSecond = nil; stuttersPerSecond = nil
    }
}
