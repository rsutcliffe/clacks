import AVFAudio
import CoreAudio
import FastLink

/// Plays the iPad's microphone into the Farside Microphone device, which apps on the Mac choose as their microphone.
final class MicOutput: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let buffer = SoundBuffer()

    /// The device our driver makes, if it has been installed.
    static func device() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var uid = "FarsideMicrophone" as CFString
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafePointer(to: &uid) {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &id)
        }
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }

    init?() {
        guard var device = Self.device(), let unit = engine.outputNode.audioUnit,
              AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr else { return nil }
        let format = AVAudioFormat(standardFormatWithSampleRate: SoundBuffer.rate, channels: 2)!
        let node = Self.node(buffer, format)
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        do { try engine.start() } catch { return nil }
    }

    func add(_ data: Data) { buffer.add(data) }
    func stop() { engine.stop() }

    // Called on the audio thread.
    private static func node(_ buffer: SoundBuffer, _ format: AVAudioFormat) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, frames, list in
            let out = UnsafeMutableAudioBufferListPointer(list)
            guard out.count == 2, let left = out[0].mData, let right = out[1].mData else { return noErr }
            buffer.read(left: left.assumingMemoryBound(to: Float.self), right: right.assumingMemoryBound(to: Float.self), frames: Int(frames))
            return noErr
        }
    }
}
