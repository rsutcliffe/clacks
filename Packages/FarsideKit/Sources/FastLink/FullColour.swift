import CoreMedia
import Foundation
import VideoToolbox

/// Whether this device can show video with colour for every pixel. The only sure answer is to decode some.
enum FullColour {
    static let canDecode: Bool = {
        guard let format = FastClient.format(VideoConfig(width: 256, height: 144, nalHeaderLength: 4, parameterSets: sample.sets)),
              let frame = FastClient.sample(sample.frame, format) else { return false }
        var specification: CFDictionary?
        #if os(iOS) && !targetEnvironment(simulator)
        // Decoding in software would be far too slow to be worth it.
        specification = [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true] as CFDictionary
        #endif
        var session: VTDecompressionSession?
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: specification,
                                           imageBufferAttributes: nil, decompressionSessionOut: &session) == noErr, let session else { return false }
        defer { VTDecompressionSessionInvalidate(session) }
        nonisolated(unsafe) var decoded = false              // the handler runs before the wait below returns
        VTDecompressionSessionDecodeFrame(session, sampleBuffer: frame, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
            decoded = status == noErr && image != nil
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        return decoded
    }()
}

extension FullColour {
    /// One black 256 by 144 frame with colour for every pixel, made by the helper's own encoder.
    static let sample = (sets: ["QAEMAf//BAgAAAMAvggAAAMAAD8XAkA=", "QgEBBAgAAAMAvggAAAMAAD+QAQEBIsQL3Isil/5c/if1NQwBAQCA", "RAHAcvBTJA=="].map { Data(base64Encoded: $0)! },
                         frame: Data(base64Encoded: "AAAAO04BBTJHVkrcXExDP5TvxRE80UOoAQAAAwABAwAAAwABAgAtxsALAAADAAADAACMqgwDkT8BDf////+AAAAAQigBrw6UsFIPXqtjWP9xL89c91ECNW1y2BBHkWnzqFS4rf74QCdnWlKryG/0kgyGkhg4NINuDSV8CgAAAwAAAwA44A==")!)
}
