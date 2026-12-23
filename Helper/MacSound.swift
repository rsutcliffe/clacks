import AVFAudio
import CoreMedia
import FastLink
import ScreenCaptureKit

/// What the Mac is playing. A capture of its own, so muting or a fault here never touches the picture.
final class MacSound: NSObject, SCStreamOutput, @unchecked Sendable {
    private let send: @Sendable (Data) -> Void
    private let queue = DispatchQueue(label: "farside.sound", qos: .userInteractive)
    private let lock = NSLock()
    private var stream: SCStream?
    private var stopped = false

    init(display: CGDirectDisplayID, send: @escaping @Sendable (Data) -> Void) {
        self.send = send
        super.init()
        Task { await start(display) }
    }

    private func start(_ display: CGDirectDisplayID) async {
        guard let shared = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true).displays.first(where: { $0.displayID == display }) else { return }
        let c = SCStreamConfiguration()
        c.capturesAudio = true
        c.sampleRate = Int(SoundBuffer.rate)
        c.channelCount = 2
        c.excludesCurrentProcessAudio = true
        c.width = 2; c.height = 2                                       // the picture is not wanted
        c.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        let stream = SCStream(filter: SCContentFilter(display: shared, excludingWindows: []), configuration: c, delegate: nil)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)      // without this it logs every dropped frame
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
            try await stream.startCapture()
        } catch { return }
        let gone = lock.withLock { self.stream = stream; return stopped }
        if gone { try? await stream.stopCapture() }
    }

    func stop() {
        let stream = lock.withLock { stopped = true; defer { self.stream = nil }; return self.stream }
        stream?.stopCapture { _ in }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, !lock.withLock({ stopped }) else { return }
        try? sample.withAudioBufferList { list, _ in
            // Floating point, one buffer for each channel, or one with both interleaved.
            guard let first = list.first, let a = first.mData?.assumingMemoryBound(to: Float.self) else { return }
            let interleaved = list.count == 1 && first.mNumberChannels == 2
            let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / (interleaved ? 2 : 1)
            let b = list.count > 1 ? list[1].mData?.assumingMemoryBound(to: Float.self) : nil
            var out = [Int16](repeating: 0, count: frames * 2)
            for i in 0..<frames {
                let left = interleaved ? a[i * 2] : a[i], right = interleaved ? a[i * 2 + 1] : (b?[i] ?? a[i])
                out[i * 2] = Int16(max(-1, min(1, left)) * 32_767).littleEndian
                out[i * 2 + 1] = Int16(max(-1, min(1, right)) * 32_767).littleEndian
            }
            send(out.withUnsafeBytes { Data($0) })
        }
    }
}
