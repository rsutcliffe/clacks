import Foundation

/// An ordered, reliable byte stream to the Mac: plain TCP or a channel inside SSH.
public protocol ByteTransport: AnyObject, Sendable {
    /// The next bytes to arrive. Throws `RFBError.closed` once the other side is gone.
    func read() async throws -> Data
    /// Queues bytes in order. `completion` runs when they have left the app.
    func write(_ data: Data, completion: @escaping @Sendable () -> Void)
    func close()
}

/// Pulls exact amounts out of the chunks a transport delivers.
package final class StreamReader {
    private let transport: any ByteTransport
    private var chunk = Data()
    private var offset = 0
    /// Told the size of each piece as it arrives, for showing how much is coming in.
    package var onRead: ((Int) -> Void)?

    package init(_ transport: any ByteTransport) { self.transport = transport }

    package func bytes(_ count: Int) async throws -> [UInt8] {
        var out: [UInt8] = []
        // Grown as data really arrives, so a false length cannot reserve memory by itself.
        out.reserveCapacity(min(count, 1 << 20))
        while out.count < count {
            if offset == chunk.count {
                chunk = try await transport.read()
                onRead?(chunk.count)
                offset = 0
                continue
            }
            let take = min(count - out.count, chunk.count - offset)
            let start = chunk.startIndex + offset
            out.append(contentsOf: chunk[start..<(start + take)])
            offset += take
        }
        return out
    }

    package func skip(_ count: Int) async throws {
        var left = count
        while left > 0 {
            if offset == chunk.count {
                chunk = try await transport.read()
                onRead?(chunk.count)
                offset = 0
                continue
            }
            let take = min(left, chunk.count - offset)
            offset += take
            left -= take
        }
    }

    package func u8() async throws -> UInt8 { try await bytes(1)[0] }
    package func u16() async throws -> UInt16 { try await bytes(2).reduce(0) { $0 << 8 | UInt16($1) } }
    package func u32() async throws -> UInt32 { try await bytes(4).reduce(0) { $0 << 8 | UInt32($1) } }

    /// Text with a 32-bit length in front, as servers send names and reasons.
    package func string(limit: Int) async throws -> String {
        let length = Int(try await u32())
        guard length <= limit else { throw RFBError.badData("text of \(length) bytes") }
        return String(decoding: try await bytes(length), as: UTF8.self)
    }
}

extension Data {
    package mutating func append(u16 value: UInt16) { append(contentsOf: [UInt8(value >> 8), UInt8(value & 0xFF)]) }
    package mutating func append(u32 value: UInt32) {
        append(contentsOf: [UInt8(value >> 24), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)])
    }
}
