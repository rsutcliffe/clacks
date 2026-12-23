import AVFAudio
import CoreAudio
import FastLink

/// Plays the Mac's sound, alongside whatever else the device is playing, and even in silent mode.
final class SoundPlayer: @unchecked Sendable {
    private let buffer: SoundBuffer
    private let engine = AVAudioEngine()
    private var observer: (any NSObjectProtocol)?

    init(_ buffer: SoundBuffer) { self.buffer = buffer }

    /// The microphone needs a session that records as well as plays.
    static func prepare(recording: Bool) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(recording ? .playAndRecord : .playback, options: recording ? [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP, .allowBluetoothA2DP] : .mixWithOthers)
        try session.setActive(true)
    }

    func start(recording: Bool = false) throws {
        try Self.prepare(recording: recording)
        let format = AVAudioFormat(standardFormatWithSampleRate: SoundBuffer.rate, channels: 2)!
        let node = Self.node(buffer, format)
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        // The engine stops when headphones come or go.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in try? self?.engine.start() }
        try engine.start()
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // Outside the main actor, because it is called on the audio thread.
    private nonisolated static func node(_ buffer: SoundBuffer, _ format: AVAudioFormat) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, frames, list in
            let out = UnsafeMutableAudioBufferListPointer(list)
            guard out.count == 2, let left = out[0].mData, let right = out[1].mData else { return noErr }
            buffer.read(left: left.assumingMemoryBound(to: Float.self), right: right.assumingMemoryBound(to: Float.self), frames: Int(frames))
            return noErr
        }
    }
}
