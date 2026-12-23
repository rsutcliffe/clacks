import AVFAudio
import CoreAudio
import FastLink

/// Plays the iPad's microphone into BlackHole, a sound device whose output Mac apps can choose as their microphone.
/// macOS has no other way, short of a sound driver of our own, to be a microphone.
final class MicOutput: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let buffer = SoundBuffer()

    /// The BlackHole device, if it has been installed.
    static func device() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return nil }
        var all = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &all) == noErr else { return nil }
        return all.first { id in
            var named = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var name: Unmanaged<CFString>?
            var length = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(id, &named, 0, nil, &length, &name) == noErr, let name else { return false }
            return (name.takeRetainedValue() as String).hasPrefix("BlackHole")
        }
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
