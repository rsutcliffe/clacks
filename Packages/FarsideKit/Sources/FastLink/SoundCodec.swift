import AVFAudio

/// Compressed sound, AAC-ELD: made for low delay, and built into both systems.
/// Both sides deal in the same 16-bit interleaved samples as uncompressed sound. One packet to a message.
enum SoundCodec {
    static let frames: AVAudioFrameCount = 480      // 10 ms
    static let bitRate = 96_000
    static var pcm: AVAudioFormat { AVAudioFormat(standardFormatWithSampleRate: SoundBuffer.rate, channels: 2)! }
    static var packed: AVAudioFormat {
        var d = AudioStreamBasicDescription()
        d.mSampleRate = SoundBuffer.rate; d.mFormatID = kAudioFormatMPEG4AAC_ELD; d.mFramesPerPacket = frames; d.mChannelsPerFrame = 2
        return AVAudioFormat(streamDescription: &d)!
    }
    static func converter() -> AVAudioConverter? {
        let c = AVAudioConverter(from: pcm, to: packed)
        c?.bitRate = bitRate
        return c
    }

    final class Encoder {
        private let converter: AVAudioConverter
        init?() { guard let c = SoundCodec.converter() else { return nil }; converter = c }

        /// The packets that are ready. Some samples wait inside for the next call.
        func encode(_ data: Data) -> [Data] {
            let count = data.count / 4
            guard count > 0, let input = AVAudioPCMBuffer(pcmFormat: SoundCodec.pcm, frameCapacity: AVAudioFrameCount(count)) else { return [] }
            input.frameLength = AVAudioFrameCount(count)
            data.withUnsafeBytes { bytes in
                for i in 0..<count {
                    for channel in 0..<2 {
                        input.floatChannelData![channel][i] = Float(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: i * 4 + channel * 2, as: Int16.self))) / 32_768
                    }
                }
            }
            var packets: [Data] = []
            nonisolated(unsafe) var pending: AVAudioPCMBuffer? = input
            while true {
                let out = AVAudioCompressedBuffer(format: SoundCodec.packed, packetCapacity: 1, maximumPacketSize: converter.maximumOutputPacketSize)
                let status = converter.convert(to: out, error: nil) { _, status in
                    status.pointee = pending == nil ? .noDataNow : .haveData
                    defer { pending = nil }
                    return pending
                }
                guard status != .error, out.packetCount > 0 else { return packets }
                packets.append(Data(bytes: out.data, count: Int(out.byteLength)))
            }
        }
    }

    final class Decoder {
        private let converter: AVAudioConverter
        init?() {
            guard let c = AVAudioConverter(from: SoundCodec.packed, to: SoundCodec.pcm) else { return nil }
            c.magicCookie = SoundCodec.converter()?.magicCookie      // the same settings on both sides give the same cookie
            converter = c
        }

        func decode(_ packet: Data) -> Data {
            guard !packet.isEmpty, packet.count <= 4_096 else { return Data() }
            let input = AVAudioCompressedBuffer(format: SoundCodec.packed, packetCapacity: 1, maximumPacketSize: packet.count)
            packet.withUnsafeBytes { input.data.copyMemory(from: $0.baseAddress!, byteCount: packet.count) }
            input.byteLength = UInt32(packet.count)
            input.packetCount = 1
            input.packetDescriptions?.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.count))
            guard let out = AVAudioPCMBuffer(pcmFormat: SoundCodec.pcm, frameCapacity: SoundCodec.frames) else { return Data() }
            nonisolated(unsafe) var pending: AVAudioCompressedBuffer? = input
            converter.convert(to: out, error: nil) { _, status in
                status.pointee = pending == nil ? .noDataNow : .haveData
                defer { pending = nil }
                return pending
            }
            var data = Data(capacity: Int(out.frameLength) * 4)
            for i in 0..<Int(out.frameLength) {
                for channel in 0..<2 {
                    let v = UInt16(bitPattern: Int16(max(-1, min(1, out.floatChannelData![channel][i])) * 32_767))
                    data.append(UInt8(v & 0xFF)); data.append(UInt8(v >> 8))
                }
            }
            return data
        }
    }
}

/// Stops sending once the Mac has been quiet for a moment.
struct SilenceGate {
    private var quietBytes = 0
    private static let tail = 48_000 / 5 * 4      // 200 ms, so nothing fading away is cut off

    mutating func passes(_ data: Data) -> Bool {
        if data.contains(where: { $0 != 0 }) { quietBytes = 0; return true }
        quietBytes = min(quietBytes + data.count, Self.tail + 1)
        return quietBytes <= Self.tail
    }
}
