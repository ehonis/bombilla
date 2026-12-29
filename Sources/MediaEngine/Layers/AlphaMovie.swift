import Accelerate
import AVFoundation
import EditorCore
import Foundation
import VideoToolbox

/// Writes pictures with transparency as HEVC with alpha, which plays in
/// hardware and is small.
final class AlphaMovie {
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let width: Int, height: Int, fps: Int
    private(set) var frames = 0

    init(_ url: URL, width: Int, height: Int, fps: Int, quality: Double) throws {
        (self.width, self.height, self.fps) = (width, height, fps)
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevcWithAlpha, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoQualityKey: quality, kVTCompressionPropertyKey_TargetQualityForAlpha as String: quality,
                AVVideoExpectedSourceFrameRateKey: fps,
            ] as [String: Any],
        ])
        input.expectsMediaDataInRealTime = false
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ])
        writer.add(input)
        guard writer.startWriting() else { throw EditorError(.io, "cannot write the rendered layer: \(writer.error?.localizedDescription ?? "")") }
        writer.startSession(atSourceTime: .zero)
    }

    func append(_ image: CGImage) async throws {
        var pb: CVPixelBuffer?
        if let pool = adaptor.pixelBufferPool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) }
        guard let pb else { throw EditorError(.io, "out of memory for the rendered layer") }
        try Self.fill(pb, with: image)
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing else { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        guard adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(fps))) else {
            throw EditorError(.io, "the rendered layer was not written: \(writer.error?.localizedDescription ?? "")")
        }
        frames += 1
    }

    func finish() async throws {
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(fps)))
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw EditorError(.io, "the rendered layer was not written: \(writer.error?.localizedDescription ?? "")") }
    }

    func cancel() { writer.cancelWriting() }

    /// Draws a picture over the whole buffer, in sRGB with straight alpha:
    /// what the render graph reads.
    static func fill(_ pb: CVPixelBuffer, with image: CGImage) throws {
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), row = CVPixelBufferGetBytesPerRow(pb)
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let base = CVPixelBufferGetBaseAddress(pb),
              let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: row, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else {
            throw EditorError(.io, "cannot draw the rendered layer")
        }
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = image.width == w && image.height == h ? .none : .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var b = vImage_Buffer(data: base, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: row)
        vImageUnpremultiplyData_RGBA8888(&b, &b, vImage_Flags(kvImageNoFlags))   // B G R A in memory: alpha last
        for (k, v) in [(kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
                       (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2),
                       (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2)] {
            CVBufferSetAttachment(pb, k, v, .shouldPropagate)
        }
    }

    /// A picture as the compositor draws stills.
    static func still(_ image: CGImage) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &pb)
        guard let pb else { throw EditorError(.io, "out of memory for the picture") }
        try fill(pb, with: image)
        return pb
    }
}
