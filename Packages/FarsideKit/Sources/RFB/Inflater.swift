import Foundation
import zlib

/// One zlib stream that lasts as long as the connection, as ZRLE and Zlib need.
final class Inflater {
    private var stream = z_stream()
    private(set) var output: UnsafeMutablePointer<UInt8>
    private var capacity = 1 << 16

    init() {
        output = .allocate(capacity: capacity)
        inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
    }

    deinit {
        inflateEnd(&stream)
        output.deallocate()
    }

    /// Unpacks `input` into `output` and returns how many bytes came out. More than `limit` is an error.
    func inflate(_ input: [UInt8], limit: Int) throws -> Int {
        var produced = 0
        try input.withUnsafeBufferPointer { source in
            stream.next_in = UnsafeMutablePointer(mutating: source.baseAddress)
            stream.avail_in = uInt(source.count)
            while true {
                if produced == capacity {
                    guard capacity < limit + 1 else { throw RFBError.badData("compressed picture too large") }
                    let bigger = min(capacity * 2, limit + 1)
                    let next = UnsafeMutablePointer<UInt8>.allocate(capacity: bigger)
                    memcpy(next, output, produced)
                    output.deallocate()
                    output = next
                    capacity = bigger
                }
                let room = capacity - produced
                stream.next_out = output + produced
                stream.avail_out = uInt(room)
                let status = zlib.inflate(&stream, Z_SYNC_FLUSH)
                produced += room - Int(stream.avail_out)
                guard produced <= limit else { throw RFBError.badData("compressed picture too large") }
                if status == Z_BUF_ERROR || (status == Z_OK && stream.avail_out > 0) || status == Z_STREAM_END { break }
                guard status == Z_OK else { throw RFBError.badData("compressed picture") }
            }
        }
        return produced
    }
}
