import CoreMedia
import Testing
import VideoToolbox

/// Whether this Mac can make the films of `Recorder`. A VM, such as a hosted runner of GitHub, may have no encoder for them.
enum Encoder {
    static let works: Bool = {
        var s: VTCompressionSession?
        guard VTCompressionSessionCreate(allocator: nil, width: 320, height: 200, codecType: kCMVideoCodecType_H264, encoderSpecification: nil, imageBufferAttributes: nil,
                                         compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &s) == noErr, let s else { return false }
        defer { VTCompressionSessionInvalidate(s) }
        return VTCompressionSessionPrepareToEncodeFrames(s) == noErr
    }()
    static let missing: Comment = "this Mac has no H.264 encoder, as some VMs"
}
