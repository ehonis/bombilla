import AVFoundation
import EditorCore
import EditorKit
import Foundation
@testable import MediaEngine
import Testing

/// Colour on a real camera file, end to end: what the compositor draws (the
/// picture the preview shows) and what an export writes, against the file
/// decoded independently (raw Y'CbCr through the file's own matrix and
/// range, no AVFoundation colour handling). Runs only when
/// `BOMBILLA_REAL_FOOTAGE` names a video file; `BOMBILLA_REAL_LOOKS` sets how many
/// random looks are tried (default 8).
@Suite("Real footage", .serialized, .enabled(if: ProcessInfo.processInfo.environment["BOMBILLA_REAL_FOOTAGE"] != nil))
struct RealFootageTests {
    let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["BOMBILLA_REAL_FOOTAGE"] ?? "/dev/null")
    let dir: URL
    let media: MediaContext

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-real-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        media = MediaContext(editor: Editor(settings: try UserSettingsStore(directory: dir.appendingPathComponent("home")), prober: AVMediaProber()))
    }

    /// R'G'B' (0-1) averaged over 4x4 blocks at a grid of points, in the
    /// displayed (rotated) picture's coordinates.
    struct Grid {
        static let cols = 12, rows = 20
        var values: [RGB]
    }

    // MARK: reading

    /// The source decoded independently: raw Y'CbCr, the file's matrix and
    /// range, the track's rotation undone by its own transform.
    func sourceGrid(at t: Double, shift: (Int, Int) = (0, 0)) async throws -> Grid {
        let a = AVURLAsset(url: url)
        let track = try #require(try await a.loadTracks(withMediaType: .video).first)
        let transform = try await track.load(.preferredTransform)
        let size = try await track.load(.naturalSize)
        let shown = CGRect(origin: .zero, size: size).applying(transform)
        let pb = try await rawFrame(a, track, at: t)
        let inverse = transform.inverted()
        return Grid(values: points(width: abs(shown.width), height: abs(shown.height)).map { p in
            // The block's centre, mapped back: a block runs the other way
            // once rotated, so its corner would not land on the same pixels.
            let s = CGPoint(x: p.x + 2 + shown.minX, y: p.y + 2 + shown.minY).applying(inverse)
            return Self.block(pb, x: Int(s.x.rounded()) - 2 + shift.0, y: Int(s.y.rounded()) - 2 + shift.1)
        })
    }

    /// The exported file decoded the same way (it is written upright).
    func exportedGrid(_ file: URL, at t: Double) async throws -> Grid {
        let a = AVURLAsset(url: file)
        let track = try #require(try await a.loadTracks(withMediaType: .video).first)
        let pb = try await rawFrame(a, track, at: t)
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        return Grid(values: points(width: Double(w), height: Double(h)).map { Self.block(pb, x: Int($0.x), y: Int($0.y)) })
    }

    /// What the compositor draws at `t` (the preview's picture), as stored.
    func compositorGrid(_ p: Project, at t: Double) async throws -> Grid {
        let built = try await CompositionBuilder().build(p)
        let r = try AVAssetReader(asset: built.composition)
        let o = AVAssetReaderVideoCompositionOutput(videoTracks: try await built.composition.loadTracks(withMediaType: .video),
                                                    videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBAHalf])
        o.videoComposition = built.videoComposition
        r.add(o)
        r.timeRange = CMTimeRange(start: CMTime(seconds: t, preferredTimescale: 600), duration: CMTime(value: 1, timescale: 60))
        r.startReading()
        let sb = try #require(o.copyNextSampleBuffer(), "no frame at \(t) s")
        let pb = try #require(CMSampleBufferGetImageBuffer(sb))
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let px = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: Float16.self)
        let row = CVPixelBufferGetBytesPerRow(pb) / 2
        return Grid(values: points(width: Double(w), height: Double(h)).map { p in
            var s = RGB(0, 0, 0)
            for dy in 0..<4 { for dx in 0..<4 {
                let i = (Int(p.y) + dy) * row + (Int(p.x) + dx) * 4
                s = s + RGB(Double(px[i]), Double(px[i + 1]), Double(px[i + 2]))
            } }
            return s * (1.0 / 16)
        })
    }

    func points(width: Double, height: Double) -> [CGPoint] {
        var out: [CGPoint] = []
        for r in 0..<Grid.rows { for c in 0..<Grid.cols {
            // Even coordinates, so a 4x4 block covers whole 2x2 chroma cells.
            let x = ((Double(c) + 0.5) / Double(Grid.cols) * width / 2).rounded(.down) * 2
            let y = ((Double(r) + 0.5) / Double(Grid.rows) * height / 2).rounded(.down) * 2
            out.append(CGPoint(x: min(x, width - 6), y: min(y, height - 6)))
        } }
        return out
    }

    /// The frame shown at `t`, as the decoder gives it (no conversion).
    func rawFrame(_ a: AVURLAsset, _ track: AVAssetTrack, at t: Double) async throws -> CVPixelBuffer {
        let r = try AVAssetReader(asset: a)
        let o = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        o.alwaysCopiesSampleData = false
        // Decoded, in the decoder's own format.
        let d = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                                                         kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                                         kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
                                                         kCVPixelFormatType_420YpCbCr8BiPlanarFullRange].map { NSNumber(value: $0) },
        ])
        _ = o
        r.add(d)
        r.timeRange = CMTimeRange(start: .zero, duration: .positiveInfinity)
        r.startReading()
        var best: CVPixelBuffer?
        while let sb = d.copyNextSampleBuffer() {
            let pts = sb.presentationTimeStamp.seconds
            if pts > t + 0.0001 { break }
            best = CMSampleBufferGetImageBuffer(sb)
        }
        r.cancelReading()
        return try #require(best, "no source frame at \(t) s")
    }

    /// Mean R'G'B' of a 4x4 block of a bi-planar Y'CbCr buffer, through its
    /// own matrix and range.
    static func block(_ pb: CVPixelBuffer, x: Int, y: Int) -> RGB {
        let f = CVPixelBufferGetPixelFormatType(pb)
        let ten = f == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange || f == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        let full = f == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange || f == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        let m = CVBufferCopyAttachment(pb, kCVImageBufferYCbCrMatrixKey, nil) as? String
        let (kr, kb) = m == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String) ? (0.2627, 0.0593)
            : m == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String) ? (0.299, 0.114) : (0.2126, 0.0722)
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        func sample(_ plane: Int, _ px: Int, _ py: Int, _ comp: Int) -> Double {
            let base = CVPixelBufferGetBaseAddressOfPlane(pb, plane)!
            let row = CVPixelBufferGetBytesPerRowOfPlane(pb, plane)
            if ten {
                let v = base.advanced(by: py * row).assumingMemoryBound(to: UInt16.self)[px * (plane == 0 ? 1 : 2) + comp]
                return Double(v >> 6) / 4   // in 8-bit units
            }
            return Double(base.advanced(by: py * row).assumingMemoryBound(to: UInt8.self)[px * (plane == 0 ? 1 : 2) + comp])
        }
        var s = RGB(0, 0, 0)
        for dy in 0..<4 { for dx in 0..<4 {
            let px = x + dx, py = y + dy
            let yv = sample(0, px, py, 0), cb = sample(1, px / 2, py / 2, 0), cr = sample(1, px / 2, py / 2, 1)
            let yn = full ? yv / 255 : (yv - 16) / 219
            let pb = full ? (cb - 128) / 255 : (cb - 128) / 224
            let pr = full ? (cr - 128) / 255 : (cr - 128) / 224
            let r = yn + 2 * (1 - kr) * pr
            let b = yn + 2 * (1 - kb) * pb
            let g = (yn - kr * r - kb * b) / (1 - kr - kb)
            s = s + RGB(r, g, b)
        } }
        return s * (1.0 / 16)
    }

    // MARK: comparing

    /// Mean and worst difference in 8-bit levels, per channel over all points.
    static func diff(_ a: Grid, _ b: Grid) -> (mean: Double, worst: Double, p95: Double) {
        var all: [Double] = []
        for (x, y) in zip(a.values, b.values) {
            all += [abs(x.x - y.x), abs(x.y - y.y), abs(x.z - y.z)].map { $0 * 255 }
        }
        all.sort()
        return (all.reduce(0, +) / Double(all.count), all.last ?? 0, all[Int(Double(all.count - 1) * 0.95)])
    }

    // MARK: projects

    func project(look: Look? = nil, seconds: Double = 2, from: Double = 0) async throws -> Project {
        let info = try await AVMediaProber().probe(url)
        let v = try #require(info.video)
        let shown = (v.width, v.height)   // as displayed: the prober applies the rotation
        var p = Project(id: "p", name: "real", settings: ProjectSettings(width: shown.0, height: shown.1, frameRate: .fps60, dynamicRange: .sdr))
        p.media = [MediaAsset(id: "src", path: url.path, name: url.lastPathComponent, fingerprint: "real", info: info)]
        var c = Clip(id: "c", asset: "src", start: .zero, duration: Time(seconds: seconds), sourceStart: Time(seconds: from), sourceDuration: Time(seconds: seconds))
        if let look { p.looks = [look]; c.look = look.id }
        var main = Track(id: "main", kind: .main, name: "Main")
        main.clips = [c]
        p.tracks = [main]
        return p
    }

    func export(_ p: Project, _ name: String) async throws -> URL {
        let preset = ExportPreset(width: p.settings.width, height: p.settings.height, frameRate: .fps60, dynamicRange: .sdr,
                                  videoCodec: .hevc, videoBitrateMbps: 120, container: .mov)
        let file = dir.appendingPathComponent(name + ".mov")
        _ = try await ExportEngine.run(project: p, revision: 1, preset: preset, options: ExportOptions(), to: file,
                                       media: media, cacheFolder: dir.appendingPathComponent("cache-" + name)) { _, _, _ in }
        return file
    }

    /// A random look: a few sliders anywhere in their range, sometimes an
    /// HSL band, from a seed so a failure can be repeated.
    static func randomLook(_ seed: Int) -> Look {
        var g = SplitMix(seed: UInt64(seed))
        var l = Look(id: EntityID("look_r\(seed)"), name: "r\(seed)")
        let sliders = Look.sliders.shuffled(using: &g)
        for s in sliders.prefix(Int.random(in: 1...6, using: &g)) {
            l[slider: s.name] = Double(Int.random(in: Int(s.range.lowerBound)...Int(s.range.upperBound), using: &g))
        }
        if Bool.random(using: &g) {
            let band = HSLBand.allCases.randomElement(using: &g)!
            l.hsl[band.rawValue] = HSLAdjust(hue: Double(Int.random(in: -100...100, using: &g)),
                                             saturation: Double(Int.random(in: -100...100, using: &g)),
                                             luminance: Double(Int.random(in: -100...100, using: &g)))
        }
        return l
    }

    // MARK: tests

    /// Raw footage: the compositor's picture is the file as stored.
    @Test func rawFootageIsDrawnAsStored() async throws {
        let p = try await project()

        for t in [0.0, 0.5, 1.5] {
            let d = Self.diff(try await compositorGrid(p, at: t), try await sourceGrid(at: t))
            print("raw at \(t) s: mean \(d.mean) p95 \(d.p95) worst \(d.worst) levels")
            #expect(d.mean < 1.0 && d.p95 < 2.5, "raw frame at \(t) s differs: \(d)")
        }
    }

    /// Raw footage exported: the file holds the same picture (HEVC 10-bit
    /// at a high rate, so only the encoder's error is left).
    @Test func rawExportIsTheSource() async throws {
        let p = try await project()
        let file = try await export(p, "raw")
        for t in [0.25, 1.0, 1.75] {
            let d = Self.diff(try await exportedGrid(file, at: t), try await sourceGrid(at: t))
            print("export at \(t) s: mean \(d.mean) p95 \(d.p95) worst \(d.worst) levels")
            #expect(d.mean < 1.5 && d.p95 < 4, "exported frame at \(t) s differs from the source: \(d)")
        }
    }

    /// Random looks: the picture stays finite and in range, a disabled look
    /// is the raw picture, and the export shows what the preview showed.
    @Test func randomLooksExportAsPreviewed() async throws {
        let n = Int(ProcessInfo.processInfo.environment["BOMBILLA_REAL_LOOKS"] ?? "") ?? 8
        let raw = try await compositorGrid(try await project(seconds: 1), at: 0.5)
        for seed in 0..<n {
            var look = Self.randomLook(seed)
            let p = try await project(look: look, seconds: 1)
            let shown = try await compositorGrid(p, at: 0.5)
            // Finite everywhere. How far a look pushes past white (it clips on
            // output, in preview and export alike) is printed, not judged.
            for v in shown.values { #expect(v.x.isFinite && v.y.isFinite && v.z.isFinite, "look \(seed) \(look): value \(v)") }
            let top = shown.values.map { max($0.x, $0.y, $0.z) }.max() ?? 0
            print("look \(seed): brightest channel \(top)")
            let file = try await export(p, "look\(seed)")
            let d = Self.diff(try await exportedGrid(file, at: 0.5), shown)
            print("look \(seed): export vs preview mean \(d.mean) p95 \(d.p95) worst \(d.worst)")
            #expect(d.mean < 1.5 && d.p95 < 4, "look \(seed) \(look): the export differs from the preview: \(d)")
            look.enabled = false
            let off = Self.diff(try await compositorGrid(try await project(look: look, seconds: 1), at: 0.5), raw)
            #expect(off.worst == 0, "look \(seed) switched off still changes the picture: \(off)")
        }
    }
}

/// A small seeded generator, so a random look can be made again.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
