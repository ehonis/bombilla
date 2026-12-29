import AVFoundation
import EditorCore
@testable import EditorKit
import Foundation
@testable import MediaEngine
import Testing

/// Covering a face, from the tracker to the exported file. The face is drawn.
@Suite("Covering faces", .serialized)
@MainActor
struct FaceTests {
    typealias Bench = LayerTests.Bench

    static func rgb(_ r: Double, _ g: Double, _ b: Double) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }

    /// A drawn head, neck and shoulders; `s` is the height of the face in
    /// pixels, `x` and `y` its center from the bottom left.
    static func draw(_ ctx: CGContext, x cx: Double, y cy: Double, size s: Double) {
        func oval(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ c: CGColor) {
            ctx.setFillColor(c)
            ctx.fillEllipse(in: CGRect(x: cx + (x - w / 2) * s, y: cy + (y - h / 2) * s, width: w * s, height: h * s))
        }
        func line(_ points: [(Double, Double)], _ width: Double, _ c: CGColor) {
            let p = points.map { CGPoint(x: cx + $0.0 * s, y: cy + $0.1 * s) }
            ctx.setStrokeColor(c)
            ctx.setLineWidth(width * s)
            ctx.setLineCap(.round)
            ctx.move(to: p[0])
            ctx.addQuadCurve(to: p[2], control: p[1])
            ctx.strokePath()
        }
        oval(0, -1.4, 2.2, 1.6, rgb(0.2, 0.3, 0.45))
        ctx.setFillColor(rgb(0.72, 0.52, 0.42))
        ctx.fill(CGRect(x: cx - 0.17 * s, y: cy - 0.8 * s, width: 0.34 * s, height: 0.4 * s))
        oval(0, 0.10, 0.88, 1.12, rgb(0.18, 0.12, 0.09))
        ctx.saveGState()
        ctx.addEllipse(in: CGRect(x: cx - 0.37 * s, y: cy - 0.52 * s, width: 0.74 * s, height: s))
        ctx.clip()
        let g = CGGradient(colorsSpace: nil, colors: [rgb(0.93, 0.74, 0.63), rgb(0.80, 0.59, 0.48), rgb(0.6, 0.42, 0.34)] as CFArray, locations: [0, 0.65, 1])!
        ctx.drawRadialGradient(g, startCenter: CGPoint(x: cx, y: cy + 0.05 * s), startRadius: 0, endCenter: CGPoint(x: cx, y: cy), endRadius: 0.6 * s, options: .drawsAfterEndLocation)
        ctx.restoreGState()
        for m in [-1.0, 1.0] {
            oval(m * 0.16, 0.10, 0.19, 0.10, rgb(0.62, 0.44, 0.37))
            oval(m * 0.16, 0.09, 0.15, 0.066, rgb(0.97, 0.96, 0.95))
            oval(m * 0.16, 0.09, 0.066, 0.066, rgb(0.25, 0.16, 0.1))
            oval(m * 0.16, 0.09, 0.03, 0.03, rgb(0.02, 0.02, 0.02))
            line([(m * 0.07, 0.18), (m * 0.18, 0.23), (m * 0.27, 0.17)], 0.03, rgb(0.2, 0.13, 0.1))
        }
        line([(-0.03, 0.06), (-0.05, -0.05), (-0.07, -0.12)], 0.02, rgb(0.6, 0.42, 0.35))
        line([(-0.07, -0.12), (0, -0.17), (0.07, -0.12)], 0.02, rgb(0.6, 0.42, 0.35))
        oval(0, -0.265, 0.25, 0.075, rgb(0.72, 0.35, 0.33))
        line([(-0.12, -0.262), (0, -0.28), (0.12, -0.262)], 0.012, rgb(0.4, 0.16, 0.16))
    }

    /// Where the drawn face is at a frame, from the top left as a fraction; nil when it is away.
    nonisolated static func place(_ i: Int) -> (x: Double, y: Double)? {
        (40..<52).contains(i) || i >= 100 ? nil : (0.3 + 0.004 * Double(i), 0.4)
    }

    /// Four seconds in which a face crosses the picture, turns away for a
    /// moment and leaves. `turn` stores it lying on its side, as phones do.
    static func movie(turn: Int = 0) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-face-\(UUID().uuidString).mov")
        let w = 640, h = 480, sideways = turn % 180 != 0
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: sideways ? h : w, AVVideoHeightKey: sideways ? w : h,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
        ])
        input.transform = CGAffineTransform(rotationAngle: Double(turn) * .pi / 180)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? EditorError.invalid("cannot write the test file") }
        writer.startSession(atSourceTime: .zero)
        for i in 0..<120 {
            let pb = LookRender.buffer(sideways ? h : w, sideways ? w : h, kCVPixelFormatType_32BGRA)
            CVPixelBufferLockBaseAddress(pb, [])
            let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb), bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                                space: CGColorSpace(name: CGColorSpace.itur_709)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            // The stored frame is the upright picture turned back.
            ctx.translateBy(x: Double(ctx.width) / 2, y: Double(ctx.height) / 2)
            ctx.rotate(by: Double(turn) * .pi / 180)
            ctx.translateBy(x: -Double(w) / 2, y: -Double(h) / 2)
            ctx.setFillColor(rgb(0.55, 0.62, 0.66))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            if let p = place(i) { draw(ctx, x: p.x * Double(w), y: (1 - p.y) * Double(h), size: 110) }
            CVPixelBufferUnlockBaseAddress(pb, [])
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            adaptor.append(pb, withPresentationTime: CMTime(value: Int64(i), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return url
    }

    /// A project with the movie on the main track, and its clip.
    static func bench(turn: Int = 0) async throws -> (Bench, clip: String, file: URL) {
        let b = try await Bench(), url = try await movie(turn: turn)
        let r = try await b.call("media.import", ["paths": .array([.string(url.path)])])
        let asset = (try await b.project).media.last!
        #expect(asset.info.video?.width == 640 && asset.info.video?.height == 480, "\(r)")
        try await b.call("clip.add", ["track": .string(try await b.project.tracks.first { $0.kind == .main }!.id.raw), "asset": .string(asset.id.raw), "id": .string("a")])
        return (b, "a", url)
    }

    static func remove(_ b: Bench, _ url: URL) async {
        if let a = try? await b.project.media.last { try? FileManager.default.removeItem(at: FaceFinder.folder(a)) }
        await b.clean()
        try? FileManager.default.removeItem(at: url)
    }

    /// The pixel at a place of the picture (the canvas is wider, so the picture stands in its middle).
    static func at(_ p: ColorTools.Pixels, _ x: Double, _ y: Double) -> (Double, Double, Double) {
        let left = (1 - (4.0 / 3) / (16.0 / 9)) / 2
        let i = (min(p.height - 1, Int(y * Double(p.height))) * p.width + min(p.width - 1, Int((left + x * (1 - 2 * left)) * Double(p.width)))) * 4
        return (Double(p.data[i]) / 255, Double(p.data[i + 1]) / 255, Double(p.data[i + 2]) / 255)
    }

    static let black = (0.0, 0.0, 0.0)

    @Test(arguments: [0, 90, 180, 270])
    func aFaceIsCoveredInEveryFrame(turn: Int) async throws {
        let (b, clip, url) = try await Self.bench(turn: turn)
        var open = try await b.call("face.check")
        #expect(open["frames"]?.doubleValue == 88, "\(open)")
        let made = try await b.call("face.track", ["clip": .string(clip)])
        #expect(made["uncovered"]?.arrayValue?.isEmpty == true, "\(made)")
        open = try await b.call("face.check")
        #expect(open["uncovered"]?.arrayValue?.isEmpty == true, "\(open)")
        // Also where it turns away, and after it has left: the box stays.
        for i in [0, 20, 45, 70, 99, 110] {
            let p = try await b.pixels(at: Double(i) / 30), f = Self.place(i) ?? (i < 60 ? (0.3 + 0.004 * Double(i), 0.4) : (0.696, 0.4))
            #expect(Self.at(p, f.x, f.y) == Self.black, "frame \(i)")
            #expect(Self.at(p, f.x + 0.07, f.y + 0.08) == Self.black, "frame \(i)")
            #expect(Self.at(p, f.x, 0.95) != Self.black && Self.at(p, 0.02, 0.05) != Self.black, "frame \(i)")
        }
        await Self.remove(b, url)
    }

    @Test func theBoxIsMovedByHandAndStaysSolidUnderLooksAndEffects() async throws {
        let (b, clip, url) = try await Self.bench()
        let made = try await b.call("face.track", ["clip": .string(clip)])
        let id = made["covers"]!.arrayValue![0]["id"]!
        // A look that lifts black and a blur: neither changes the box, and nothing of the face leaks out.
        try await b.call("look.create", ["name": .string("Bright"), "id": .string("l")])
        try await b.call("look.update", ["id": .string("l"), "exposure": .number(80), "blacks": .number(100), "fade": .number(100)])
        try await b.call("look.assign", ["look": .string("l"), "clips": .array([.string(clip)])])
        #expect(Self.at(try await b.pixels(at: 1), 0.42, 0.4) == Self.black)
        // Moved away at one second: the face shows there and is reported.
        try await b.call("cover.pin", ["id": id, "time": .number(1), "x": .number(0.8), "blend": .number(0.3)])
        #expect(Self.at(try await b.pixels(at: 1), 0.8, 0.4) == Self.black)
        #expect(Self.at(try await b.pixels(at: 1), 0.42, 0.4) != Self.black)
        #expect(Self.at(try await b.pixels(at: 0.5), 0.36, 0.4) == Self.black)
        let open = try await b.call("face.check"), first = try #require(open["uncovered"]?.arrayValue?.first)
        #expect(first["from"]!.doubleValue! > 0.6 && first["to"]!.doubleValue! < 1.4, "\(open)")
        try await b.call("cover.unpin", ["id": id])
        #expect(Self.at(try await b.pixels(at: 1), 0.42, 0.4) == Self.black)
        // One clip can leave it out.
        try await b.call("cover.show", ["clip": .string(clip), "shown": .bool(false)])
        #expect(Self.at(try await b.pixels(at: 1), 0.42, 0.4) != Self.black)
        await Self.remove(b, url)
    }

    @Test func aBoxMovedInPlaceLooksLikeAFreshOne() async throws {
        let (b, clip, url) = try await Self.bench()
        try await b.call("cover.add", ["clip": .string(clip), "x": .number(0.5), "y": .number(0.5), "color": .string("#3366CC"), "id": .string("box")])
        let old = try await CompositionBuilder().build(try await b.project)
        try await b.call("cover.pin", ["id": .string("box"), "time": .number(1), "x": .number(0.2)])
        let p = try await b.project, fresh = try await CompositionBuilder().build(p), t = Time(seconds: 1)
        func pixels(_ c: BuiltComposition) async throws -> ColorTools.Pixels { ColorTools.Pixels(try await FrameCapture.timelineFrame(c, at: t, maxWidth: nil)) }
        let before = try await pixels(old)
        old.setLive(p)
        let after = try await pixels(old)
        #expect(after.data != before.data)
        #expect(after.data == (try await pixels(fresh)).data)
        #expect(LayerTests.near(Self.at(after, 0.2, 0.5), (LayerTests.shown(0x33), LayerTests.shown(0x66), LayerTests.shown(0xCC)), 0.03), "\(Self.at(after, 0.2, 0.5))")
        await Self.remove(b, url)
    }

    @Test func anExportSaysWhereAFaceShows() async throws {
        let (b, clip, url) = try await Self.bench()
        func export(_ name: String) async throws -> JSONValue {
            let r = try await b.call("export.start", ["path": .string(b.dir.appendingPathComponent(name).path), "preset": .string("reel")])
            let j = try await b.runtime.jobs.wait(r["jobId"]!.stringValue!, timeout: 120)
            return try #require(j.result, "\(j.error ?? "")")
        }
        try await b.call("face.track", ["clip": .string(clip)])
        let good = try await export("a.mp4")
        #expect(good["warnings"] == nil, "\(good)")
        let id = (try await b.project).covers[0].id.raw
        try await b.call("cover.update", ["id": .string(id), "from": .number(1)])
        let bad = try await export("b.mp4")
        #expect(bad["warnings"]?.arrayValue?.first?.stringValue?.contains("30 frames") == true, "\(bad)")
        await Self.remove(b, url)
    }
}
