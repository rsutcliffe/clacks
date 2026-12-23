import CoreMedia
import Foundation
import VideoToolbox

struct EncodedFrame: Sendable {
    var isKeyframe: Bool
    var data: Data
    var config: VideoConfig?
}

/// Hardware HEVC for a desktop. Plain real-time mode, because TBDisplay measured the "low latency" rate control
/// at 41 ms a frame against 11 ms for this at 4480 x 2520.
final class VideoEncoder: @unchecked Sendable {
    let width: Int, height: Int, fps: Int, fullColour: Bool, highRange: Bool
    private let session: VTCompressionSession
    var needsKeyframe = true                    // touch on the session's queue only

    init(width: Int, height: Int, fps: Int, bitrate: Int, fullColour: Bool = false, highRange: Bool = false) throws {
        self.width = width
        self.height = height
        self.fps = fps
        self.fullColour = fullColour
        self.highRange = highRange
        #if os(macOS)
        let specification = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary
        #else
        let specification: CFDictionary? = nil
        #endif
        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_HEVC,
                                                encoderSpecification: specification, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                                outputCallback: nil, refcon: nil, compressionSessionOut: &created)
        guard status == noErr, let created else { throw LinkError.refused("This Mac could not start its video encoder (\(status)).") }
        session = created
        let settings: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_HEVC_Main_AutoLevel,
            kVTCompressionPropertyKey_AverageBitRate: bitrate,
            kVTCompressionPropertyKey_ExpectedFrameRate: fps,
            // The link never loses a frame, so a keyframe is only needed when the iPad asks. Regular ones would be bursts.
            kVTCompressionPropertyKey_MaxKeyFrameInterval: 1_000_000,
            kVTCompressionPropertyKey_ColorPrimaries: kCVImageBufferColorPrimaries_P3_D65,
            kVTCompressionPropertyKey_TransferFunction: kCVImageBufferTransferFunction_ITU_R_709_2,
            kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
        ]
        for (key, value) in settings { VTSessionSetProperty(session, key: key, value: value as CFTypeRef) }
        // Brighter than white: ten bits, the wider HDR colours, and its own brightness curve.
        if highRange {
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_HEVC_Main10_AutoLevel)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_2020)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_TransferFunction, value: kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_YCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_2020)
        }
        // Brighter than white: ten bits, the wider HDR colours, and its own brightness curve.
        if highRange {
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_HEVC_Main10_AutoLevel)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_2020)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_TransferFunction, value: kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_YCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_2020)
        }
        // Colour for every pixel, so thin coloured text stays sharp. Apple's encoder lists this profile but the SDK
        // has no name for it. An encoder without it refuses, and keeps the ordinary profile set above.
        if fullColour { VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: (highRange ? "HEVC_Main44410_AutoLevel" : "HEVC_Main444_AutoLevel") as CFString) }
        VTCompressionSessionPrepareToEncodeFrames(session)
    }

    deinit { VTCompressionSessionInvalidate(session) }

    func setBitrate(_ bitrate: Int) { VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber) }

    /// `completion` runs once, on an encoder thread, with nil if the frame could not be encoded.
    func encode(_ image: CVPixelBuffer, at time: CMTime, completion: @escaping @Sendable (EncodedFrame?) -> Void) {
        let options = needsKeyframe ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        needsKeyframe = false
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: image, presentationTimeStamp: time, duration: .invalid,
                                                     frameProperties: options, infoFlagsOut: nil) { [width, height] status, _, sample in
            guard status == noErr, let sample, let block = CMSampleBufferGetDataBuffer(sample) else { completion(nil); return }
            let length = CMBlockBufferGetDataLength(block)
            var data = Data(count: length)
            let copied = data.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
            guard copied == kCMBlockBufferNoErr else { completion(nil); return }
            let attachments = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]])?.first
            let isKeyframe = !(attachments?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
            var config: VideoConfig?
            if isKeyframe, let format = CMSampleBufferGetFormatDescription(sample) { config = Self.config(format, width, height) }
            completion(EncodedFrame(isKeyframe: isKeyframe, data: data, config: config))
        }
        if status != noErr { completion(nil) }
    }

    private static func config(_ format: CMFormatDescription, _ width: Int, _ height: Int) -> VideoConfig? {
        var count = 0
        var nal: Int32 = 0
        guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                                                                 parameterSetCountOut: &count, nalUnitHeaderLengthOut: &nal) == noErr else { return nil }
        var sets: [Data] = []
        for index in 0..<count {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: index, parameterSetPointerOut: &pointer,
                                                                     parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
                  let pointer else { return nil }
            sets.append(Data(bytes: pointer, count: size))
        }
        return VideoConfig(width: UInt32(width), height: UInt32(height), nalHeaderLength: UInt8(nal), parameterSets: sets)
    }
}
