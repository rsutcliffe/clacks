import Foundation

public struct PointerButtons: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let left = PointerButtons(rawValue: 1), middle = PointerButtons(rawValue: 2), right = PointerButtons(rawValue: 4)
    public static let scrollUp = PointerButtons(rawValue: 8), scrollDown = PointerButtons(rawValue: 16)
    public static let scrollLeft = PointerButtons(rawValue: 32), scrollRight = PointerButtons(rawValue: 64)
}

/// Sends keys and pointer events without ever waiting for the picture.
/// When the link is behind, pointer moves are replaced by the newest one. Clicks and keys are never dropped.
final class InputSender: @unchecked Sendable {
    private let transport: any ByteTransport
    /// Recursive, because a closed SSH channel fails a write on the spot and calls back while the lock is held.
    private let lock = NSRecursiveLock()
    private var movesInFlight = 0
    private var waitingMove: Data?
    private var lastButtons = PointerButtons()

    init(_ transport: any ByteTransport) { self.transport = transport }

    func pointer(x: Int, y: Int, buttons: PointerButtons) {
        var message = Data([5, buttons.rawValue])
        message.append(u16: UInt16(clamping: x))
        message.append(u16: UInt16(clamping: y))
        lock.withLock {
            guard buttons == lastButtons else {
                lastButtons = buttons
                flushMove()
                send(message)
                return
            }
            if movesInFlight >= 2 { waitingMove = message } else { sendMove(message) }
        }
    }

    func key(_ keysym: UInt32, down: Bool) {
        var message = Data([4, down ? 1 : 0, 0, 0])
        message.append(u32: keysym)
        lock.withLock {
            flushMove()
            send(message)
        }
    }

    func send(_ data: Data) { transport.write(data, completion: {}) }

    private func flushMove() {
        if let move = waitingMove { waitingMove = nil; send(move) }
    }

    private func sendMove(_ message: Data) {
        movesInFlight += 1
        transport.write(message) { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                self.movesInFlight -= 1
                if let next = self.waitingMove { self.waitingMove = nil; self.sendMove(next) }
            }
        }
    }
}
