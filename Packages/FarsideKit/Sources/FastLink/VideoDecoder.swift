import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Turns the helper's compressed frames into pictures a Metal view can draw. `decode` is called from one queue.
public final class VideoDecoder: @unchecked Sendable {
    private var session: VTDecompressionSession?
    private let lock = NSLock()
    private var failed = false
    /// The picture, and when its frame arrived.
    private let onPicture: @Sendable (CVPixelBuffer, Double) -> Void
    /// A frame could not be decoded, so the next one needs to stand on its own.
    private let onLost: @Sendable () -> Void

    public init(onPicture: @escaping @Sendable (CVPixelBuffer, Double) -> Void, onLost: @escaping @Sendable () -> Void) {
        self.onPicture = onPicture; self.onLost = onLost
    }

    deinit { if let session { VTDecompressionSessionInvalidate(session) } }

    public func decode(_ sample: VideoSample) {
        guard let format = CMSampleBufferGetFormatDescription(sample.buffer) else { return }
        // A new session after a failure, because iPadOS takes the decoder away from an app that leaves the screen.
        let broken = lock.withLock { defer { failed = false }; return failed }
        if let old = session, broken || !VTDecompressionSessionCanAcceptFormatDescription(old, formatDescription: format) {
            VTDecompressionSessionInvalidate(old)
            session = nil
        }
        if session == nil {
            // High dynamic range keeps its ten bits.
            let curve = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
            let highRange = curve == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String
            let wanted: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: highRange ? kCVPixelFormatType_ARGB2101010LEPacked : kCVPixelFormatType_32BGRA,
                                           kCVPixelBufferMetalCompatibilityKey: true]
            VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
                                         imageBufferAttributes: wanted as CFDictionary, decompressionSessionOut: &session)
        }
        guard let session else { onLost(); return }
        let arrived = sample.arrived
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample.buffer, flags: [._EnableAsynchronousDecompression], infoFlagsOut: nil) { [weak self] status, _, image, _, _ in
            guard let self else { return }
            if status == noErr, let image { onPicture(image, arrived) } else { lose() }
        }
        if status != noErr { lose() }
    }

    private func lose() {
        lock.withLock { failed = true }
        onLost()
    }
}
