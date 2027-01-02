import AVFoundation
import CoreImage
import EditorCore
import EditorKit

/// A small still of a finished file, as the stage shows that frame on a display without HDR.
///
/// From an HLG film the system's own still comes out dark, its white titles at two thirds: it does
/// not bring HLG's white (203 of 1000 cd/m²) up to the white of a picture. Here that is done on
/// the stored values, with the formula of `sdrView` in Shaders.swift.
public enum FinishedStill {
    /// The frame at one second, or the middle of a shorter film. `size` bounds both sides.
    public static func make(_ path: String, size: CGFloat) async throws -> CGImage {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw EditorError.invalid("\(path) has no video") }
        let length = try await asset.load(.duration).seconds
        let at = CMTime(seconds: length.isFinite ? min(1, length / 2) : 0, preferredTimescale: 600)
        let hlg = try await track.load(.formatDescriptions).contains {
            CMFormatDescriptionGetExtension($0, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String
        }
        if hlg, let image = try? await MediaReads.pictures.run({ try await bright(path, at: at, size: size) }) { return image }
        let g = AVAssetImageGenerator(asset: asset)
        (g.appliesPreferredTrackTransform, g.maximumSize) = (true, CGSize(width: size, height: size))
        return try await g.image(at: at).image
    }

    private static func bright(_ path: String, at: CMTime, size: CGFloat) async throws -> CGImage {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw EditorError.invalid("\(path) has no video") }
        let (natural, turn) = try await track.load(.naturalSize, .preferredTransform)
        let k = min(1, size / max(natural.width, natural.height, 1))
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: at, duration: CMTime(seconds: 1, preferredTimescale: 600))
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: max(2, Int(natural.width * k)),
            kCVPixelBufferHeightKey as String: max(2, Int(natural.height * k)),
        ])
        reader.add(out)
        guard reader.startReading() else { throw reader.error ?? EditorError(.io, "the film cannot be read") }
        defer { reader.cancelReading() }
        guard let sample = out.copyNextSampleBuffer(), let pixels = CMSampleBufferGetImageBuffer(sample) else { throw reader.error ?? EditorError(.io, "the film has no frame there") }
        let w = CVPixelBufferGetWidth(pixels), h = CVPixelBufferGetHeight(pixels)
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        if let base = CVPixelBufferGetBaseAddress(pixels) {
            let row = CVPixelBufferGetBytesPerRow(pixels)
            let light = (0...255).map { hlgInverse(Float($0) / 255) }
            for y in 0..<h {
                let p = base.advanced(by: y * row).assumingMemoryBound(to: UInt8.self)
                for x in 0..<w {
                    let c = sdr(SIMD3(light[Int(p[x * 4 + 2])], light[Int(p[x * 4 + 1])], light[Int(p[x * 4])])), i = (y * w + x) * 4
                    (bytes[i], bytes[i + 1], bytes[i + 2]) = (UInt8(c.x * 255 + 0.5), UInt8(c.y * 255 + 0.5), UInt8(c.z * 255 + 0.5))
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(pixels, .readOnly)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let data = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw EditorError(.io, "the still cannot be made") }
        let degrees = ((Int((atan2(turn.b, turn.a) * 180 / .pi).rounded()) % 360) + 360) % 360
        guard degrees != 0 else { return image }
        let turned = CIImage(cgImage: image).oriented(MatteStore.orientation(degrees))
        return CIContext().createCGImage(turned, from: turned.extent.integral) ?? image
    }

    static func hlgInverse(_ s: Float) -> Float { s <= 0.5 ? s * s / 3 : (exp((s - 0.55991073) / 0.17883277) + 0.28466892) / 12 }

    /// `convertSpace(rgb, 2)` of the shaders, from scene light.
    static func sdr(_ e: SIMD3<Float>) -> SIMD3<Float> {
        let y = max(0.2627 * e.x + 0.6780 * e.y + 0.0593 * e.z, 1e-6), d = e * (pow(y, 0.2) / 0.203)
        let lin = SIMD3(1.6605 * d.x - 0.5876 * d.y - 0.0728 * d.z, -0.1246 * d.x + 1.1329 * d.y - 0.0083 * d.z, -0.0182 * d.x - 0.1006 * d.y + 1.1187 * d.z)
        func shown(_ v: Float) -> Float {
            let v = max(v, 0), over = max(v - 0.8, 0)
            return pow(min(min(v, 0.8) + over / (1 + over * 5), 1), 1 / 2.4)
        }
        return SIMD3(shown(lin.x), shown(lin.y), shown(lin.z))
    }
}
