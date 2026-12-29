import CoreGraphics
import EditorCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One frame of the timeline as a finished picture.
public enum Still {
    /// The part of a canvas with a shape like "4:5": as large as fits, its
    /// center at `x`, `y` as far as the edges allow. Whole pixels.
    public static func crop(width w: Int, height h: Int, aspect: String, x: Double = 0.5, y: Double = 0.5) throws -> CGRect {
        let parts = aspect.split(whereSeparator: { ":x/".contains($0) }).compactMap { Double($0) }
        guard parts.count == 2, parts[0] > 0, parts[1] > 0, case let ratio = parts[0] / parts[1], (0.05...20).contains(ratio) else {
            throw EditorError.invalid("aspect is width:height, for example 4:5", parameter: "aspect")
        }
        let cw = max(1, Int(min(Double(w), Double(h) * ratio).rounded())), ch = max(1, Int(min(Double(h), Double(w) / ratio).rounded()))
        func edge(_ center: Double, _ size: Int, _ whole: Int) -> Int { min(max(0, Int((center * Double(whole) - Double(size) / 2).rounded())), whole - size) }
        guard x.isFinite, y.isFinite, abs(x) < 100, abs(y) < 100 else { throw EditorError.invalid("x and y are 0 to 1", parameter: "x") }
        return CGRect(x: edge(x, cw, w), y: edge(y, ch, h), width: cw, height: ch)
    }

    public static func capture(_ media: MediaContext, at time: Time, aspect: String?, x: Double = 0.5, y: Double = 0.5, width: Int? = nil) async throws -> CGImage {
        let (built, problems) = try await media.finished { TimeRange(start: time.snapped(to: $0.frameRate), duration: $0.frameRate.frameDuration) }
        if let first = problems.first { throw EditorError(.conflict, first) }
        var image = try await FrameCapture.timelineFrame(built, at: time.snapped(to: built.frameRate), maxWidth: nil)
        if let aspect {
            guard let cut = image.cropping(to: try crop(width: image.width, height: image.height, aspect: aspect, x: x, y: y)) else { throw EditorError(.io, "cannot cut the picture") }
            image = cut
        }
        guard let width, width != image.width else { return image }
        guard (1...16384).contains(width), case let height = max(1, Int((Double(image.height) * Double(width) / Double(image.width)).rounded())),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw EditorError.invalid("width must be 1 to 16384", parameter: "width") }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage() ?? image
    }

    public static func encode(_ image: CGImage, as ext: String, quality: Double = 0.95) throws -> Data {
        let type: UTType? = switch ext.lowercased() { case "png": .png; case "jpg", "jpeg": .jpeg; default: nil }
        guard let type else { throw EditorError.invalid("the file must end in .png or .jpg", parameter: "path") }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { throw EditorError(.io, "cannot encode the picture") }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: min(max(quality, 0), 1)] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw EditorError(.io, "cannot encode the picture") }
        return data as Data
    }
}
