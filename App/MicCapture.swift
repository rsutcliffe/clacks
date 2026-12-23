import AVFAudio
import FastLink

/// This device's microphone, as 48 kHz two-channel 16-bit samples.
final class MicCapture {
    private let engine = AVAudioEngine()

    struct Unavailable: LocalizedError {
        var errorDescription: String? { "There is no microphone to use." }
    }

    /// Call once the audio session allows recording.
    func start(_ send: @escaping @Sendable (Data) -> Void) throws {
        let input = engine.inputNode
        try? input.setVoiceProcessingEnabled(true)          // so the Mac's own sound from the speaker is not sent back to it
        let from = input.outputFormat(forBus: 0)
        guard from.sampleRate > 0, from.channelCount > 0, let converter = AVAudioConverter(from: from, to: Self.wanted) else { throw Unavailable() }
        Self.tap(input, from, converter, send)
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    private static var wanted: AVAudioFormat { AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: SoundBuffer.rate, channels: 2, interleaved: true)! }

    // Outside the main actor, because it is called on an audio thread.
    private nonisolated static func tap(_ input: AVAudioInputNode, _ from: AVAudioFormat, _ converter: AVAudioConverter, _ send: @escaping @Sendable (Data) -> Void) {
        nonisolated(unsafe) let converter = converter
        input.installTap(onBus: 0, bufferSize: 960, format: from) { buffer, _ in
            let room = AVAudioFrameCount(Double(buffer.frameLength) * SoundBuffer.rate / from.sampleRate) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: room) else { return }
            nonisolated(unsafe) var pending: AVAudioPCMBuffer? = buffer
            converter.convert(to: out, error: nil) { _, status in
                status.pointee = pending == nil ? .noDataNow : .haveData
                defer { pending = nil }
                return pending
            }
            guard out.frameLength > 0, let samples = out.int16ChannelData else { return }
            send(Data(bytes: samples[0], count: Int(out.frameLength) * 4))
        }
    }
}
