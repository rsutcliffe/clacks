import AVFoundation
import QuartzCore

/// Saves what arrives from the Mac to a film file, without encoding the picture again. A change of picture size
/// starts a new file, as one track cannot change size.
public final class Recorder: @unchecked Sendable {
    private let folder: URL, name: String, withSound: Bool
    private let onFailure: @Sendable (String) -> Void
    private let queue = DispatchQueue(label: "farside.recorder", qos: .userInitiated)
    private let writing = DispatchGroup()
    // Only touched on the queue.
    private var writer: AVAssetWriter?, picture: AVAssetWriterInput?, sound: AVAssetWriterInput?
    private var size = CMVideoDimensions(width: 0, height: 0)
    private var lastPicture = 0.0, soundEnd = 0.0
    private var files: [URL] = []
    private var over = false

    public init(folder: URL, name: String, withSound: Bool, onFailure: @escaping @Sendable (String) -> Void) {
        self.folder = folder; self.name = name; self.withSound = withSound; self.onFailure = onFailure
    }

    public func add(_ sample: VideoSample) { queue.async { self.take(sample) } }
    /// 48 kHz, two channels, 16-bit, as it comes from the helper.
    public func add(sound data: Data) {
        let now = CACurrentMediaTime()
        queue.async { self.take(sound: data, at: now) }
    }

    /// The files written. Empty when no picture that stands on its own ever came.
    public func finish() async -> [URL] {
        let now = CACurrentMediaTime()
        return await withCheckedContinuation { done in
            queue.async {
                self.close(at: now)
                self.over = true
                self.writing.notify(queue: self.queue) { done.resume(returning: self.files.filter { FileManager.default.fileExists(atPath: $0.path) }) }
            }
        }
    }

    private func take(_ sample: VideoSample) {
        guard !over, let format = CMSampleBufferGetFormatDescription(sample.buffer) else { return }
        let next = CMVideoFormatDescriptionGetDimensions(format)
        if writer != nil, next.width != size.width || next.height != size.height { close(at: sample.arrived) }
        if writer == nil {
            guard sample.isKeyframe else { return }
            guard open(format, at: sample.arrived) else { return }
            size = next
        }
        guard let picture else { return }
        fill(until: sample.arrived - 0.25, after: 0.25)
        // Two frames can come off the network in the same instant, and a film's times must only go forward.
        let time = max(sample.arrived, lastPicture + 0.001)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: Self.time(time), decodeTimeStamp: .invalid)
        var copy: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sample.buffer, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                                    sampleBufferOut: &copy) == noErr, let copy else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(copy, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_NotSync] = !sample.isKeyframe
        }
        if !picture.isReadyForMoreMediaData {
            if writer?.status == .failed { fail() }
            return
        }
        guard picture.append(copy) else { return fail() }
        lastPicture = time
    }

    private func take(sound data: Data, at now: Double) {
        guard !over, writer != nil, sound != nil, data.count >= 4 else { return }
        // Packets follow one another. Only a real silence moves the clock on.
        fill(until: now, after: 0.25)
        append(data)
    }

    private static let oneSecondSilence = Data(count: Int(SoundBuffer.rate) * 4)

    /// The encoder closes up gaps, so a silence has to be written as one, or the sound runs ahead of the picture.
    /// Uses one reusable silence buffer and never sleeps on the queue.
    private func fill(until time: Double, after gap: Double) {
        guard sound != nil, time - soundEnd > gap else { return }
        var frames = Int((time - soundEnd) * SoundBuffer.rate)
        let maxChunk = Int(SoundBuffer.rate)
        while frames > 0 {
            let some = min(frames, maxChunk)
            let chunk = some == maxChunk ? Self.oneSecondSilence : Self.oneSecondSilence.prefix(some * 4)
            guard append(chunk) else { return }
            frames -= some
        }
    }

    @discardableResult private func append(_ data: Data) -> Bool {
        guard let sound else { return false }
        guard sound.isReadyForMoreMediaData else {
            if writer?.status == .failed { fail() }
            return false
        }
        let frames = data.count / 4
        var description = AudioStreamBasicDescription(mSampleRate: SoundBuffer.rate, mFormatID: kAudioFormatLinearPCM,
                                                      mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 4,
                                                      mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?, block: CMBlockBuffer?, sample: CMSampleBuffer?
        guard CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                                             extensions: nil, formatDescriptionOut: &format) == noErr, let format,
              CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: frames * 4, blockAllocator: nil, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: frames * 4, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr, let block,
              data.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: frames * 4) }) == noErr,
              CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: frames,
                                                                   presentationTimeStamp: Self.time(soundEnd), packetDescriptions: nil, sampleBufferOut: &sample) == noErr,
              let sample else { return false }
        guard sound.append(sample) else {
            if writer?.status == .failed { fail() }
            return false
        }
        soundEnd += Double(frames) / SoundBuffer.rate
        return true
    }

    private func open(_ format: CMFormatDescription, at time: Double) -> Bool {
        // Never a name in use: a change of size, or a second recording in the same second, takes the next number.
        var url = folder.appending(path: "\(name).mov"), number = 1
        while FileManager.default.fileExists(atPath: url.path) { number += 1; url = folder.appending(path: "\(name) \(number).mov") }
        do {
            let next = try AVAssetWriter(outputURL: url, fileType: .mov)
            next.movieFragmentInterval = CMTime(value: 5, timescale: 1)      // most of it survives if the app is ended
            let video = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
            video.expectsMediaDataInRealTime = true
            next.add(video)
            if withSound {
                let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: SoundBuffer.rate,
                                                                                   AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 160_000])
                audio.expectsMediaDataInRealTime = true
                next.add(audio)
                sound = audio
            }
            guard next.startWriting() else { throw next.error ?? CocoaError(.fileWriteUnknown) }
            next.startSession(atSourceTime: Self.time(time))
            writer = next; picture = video; files.append(url); soundEnd = time
            return true
        } catch {
            over = true
            onFailure(error.localizedDescription)
            return false
        }
    }

    private func close(at time: Double) {
        guard let writer else { return }
        fill(until: time, after: 0.02)
        picture?.markAsFinished()
        sound?.markAsFinished()
        // The last picture stays up until now: a still screen sends nothing.
        writer.endSession(atSourceTime: Self.time(max(time, lastPicture)))
        writing.enter()
        nonisolated(unsafe) let finished = writer
        writer.finishWriting { [writing, onFailure] in
            if finished.status == .failed { onFailure(finished.error?.localizedDescription ?? "The file could not be finished.") }
            writing.leave()
        }
        self.writer = nil; picture = nil; sound = nil
    }

    private func fail() {
        let why = writer?.error?.localizedDescription ?? "The file could not be written."
        close(at: lastPicture)
        over = true
        onFailure(why)
    }

    private static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 90_000) }
}
