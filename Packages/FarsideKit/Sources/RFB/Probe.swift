import Foundation

/// What a Screen Sharing server does when offered the quicker parts of the protocol that Clacks does not use yet.
public struct RFBProbe: Equatable, Sendable {
    /// The encoding of the first piece of picture sent. 7 is Tight.
    public var encoding: Int32
    /// The server said it can send changes without being asked for each one.
    public var continuousUpdates = false
    public var fences = false
    public var usesTight: Bool { encoding == 7 }
}

/// Where the probe had got to when it failed.
public struct RFBProbeFailure: LocalizedError {
    public let step: String
    public let underlying: any Error
    public var errorDescription: String? { "\(underlying.localizedDescription) (while \(step))" }
}

extension RFBClient {
    /// Signs in, offers Tight, continuous updates and fences, and reports what comes back. Then the connection is done with.
    public func probe(plainOnly: Bool = false, seconds: Int = 20) async throws -> RFBProbe {
        let watchdog = Task { [weak self] in
            try await Task.sleep(for: .seconds(seconds))
            self?.close()
        }
        defer { watchdog.cancel(); close() }
        var step = "signing in"
        do {
        try await signIn()
        step = "opening the session"
        input.send(Data([1]))
        let width = try await reader.u16(), height = try await reader.u16()
        try await reader.skip(16)
        _ = try await reader.string(limit: 4096)
        input.send(Data([0, 0, 0, 0] + ColourDepth.full.wireFormat))
        // Tight, continuous updates, fence, a JPEG quality, a compression level, and plain pictures to fall back on.
        let offered: [Int32] = plainOnly ? [0] : [7, -313, -312, -26, -250, 0]
        var message = Data([2, 0])
        message.append(u16: UInt16(offered.count))
        for one in offered { message.append(u32: UInt32(bitPattern: one)) }
        input.send(message)
        var request = Data([3, 0, 0, 0, 0, 0])
        request.append(u16: width); request.append(u16: height)
        input.send(request)
        step = "waiting for the first picture"

        var found = RFBProbe(encoding: 0)
        while true {
            switch try await reader.u8() {
            case 0:
                try await reader.skip(1)
                _ = try await reader.u16()
                try await reader.skip(8)
                found.encoding = Int32(bitPattern: try await reader.u32())
                return found
            case 2: break
            case 3:
                try await reader.skip(3)
                try await reader.skip(abs(Int(Int32(bitPattern: try await reader.u32()))))
            case 150: found.continuousUpdates = true
            case 248:
                try await reader.skip(7)
                try await reader.skip(Int(try await reader.u8()))
                found.fences = true
            case let other: throw RFBError.badData("message \(other)")
            }
        }
        } catch { throw RFBProbeFailure(step: step, underlying: error) }
    }
}
