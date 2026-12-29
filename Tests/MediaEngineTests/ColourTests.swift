import AVFoundation
import CoreVideo
import EditorCore
import EditorKit
import Foundation
@testable import MediaEngine
import Testing
import VideoToolbox

@Suite("Curves, tables, glow and film", .serialized)
struct ColourTests {
    static let w = 270, h = 480

    /// Ramps of grey, skin, blue and green, and a lamp.
    static func scene(_ x: Int, _ y: Int) -> RGB {
        if (x - 190) * (x - 190) + (y - 120) * (y - 120) < 900 { return RGB(255, 236, 200) / 255 }
        let t = Double(x) / Double(w - 1)
        if y < 240 { return RGB(repeating: Double(x * 255 / (w - 1)) / 255) }
        let c = y < 320 ? RGB(0.87, 0.67, 0.55) : y < 400 ? RGB(0.25, 0.45, 0.85) : RGB(0.35, 0.6, 0.25)
        return c * (0.2 + 0.8 * t)
    }

    static func builtIn(_ name: String) throws -> Look {
        let f = try #require(AppResources.url("Looks", inSourceTree: "Looks"))
        return try JSONDecoder().decode(Look.self, from: Data(contentsOf: f.appendingPathComponent(name + ".json")))
    }

    @Test func builtInLooksAreSound() throws {
        #expect(ToolCatalog.builtInLooks.contains("Last light"))
        for n in ToolCatalog.builtInLooks {
            let l = try Self.builtIn(n)
            try l.validate()
            #expect(l.name == n)
        }
    }

    /// "Last light" was designed as an ffmpeg filter chain. The numbers are
    /// what ffmpeg 8 gives for the same picture without its noise:
    /// eq=saturation=0.85, curves, a warm screen of the blurred highlights
    /// (gblur sigma 22 on a 1080 frame), vignette=PI/4.
    @Test func lastLightIsTheLookItWasDrawnAfter() async throws {
        let reference: [(Int, Int, Double, Double, Double)] = [
            (20, 60, 4, 6, 6), (75, 60, 16, 18, 15), (135, 60, 43, 38, 27), (190, 60, 76, 62, 39),
            (235, 60, 102, 79, 49), (20, 120, 6, 9, 9), (75, 120, 22, 25, 21), (135, 120, 59, 52, 37),
            (190, 120, 188, 137, 68), (235, 120, 141, 109, 68), (20, 160, 7, 10, 10), (75, 160, 25, 29, 24),
            (135, 160, 67, 60, 42), (190, 160, 123, 98, 62), (235, 160, 162, 125, 79), (20, 280, 17, 18, 15),
            (75, 280, 40, 32, 23), (135, 280, 75, 50, 34), (190, 280, 112, 64, 38), (235, 280, 132, 74, 40),
            (20, 360, 6, 11, 15), (75, 360, 11, 18, 25), (135, 360, 14, 25, 35), (190, 360, 17, 31, 44),
            (235, 360, 17, 33, 49), (20, 440, 5, 8, 6), (75, 440, 8, 15, 8), (135, 440, 12, 22, 11),
            (190, 440, 14, 27, 11), (235, 440, 17, 30, 11),
        ]
        var l = try Self.builtIn("Last light")
        l.grain = 0
        let p = try await LookRender.render(l, width: Self.w, height: Self.h, pixel: Self.scene)
        var worst = 0.0, sum = 0.0
        for (x, y, r, g, b) in reference {
            let d = p.at(x, y) * 255 - RGB(r, g, b), m = max(abs(d.x), abs(d.y), abs(d.z))
            if m > 3 { print("[last light] \(x),\(y): \(p.at(x, y) * 255) for \((r, g, b))") }
            worst = max(worst, m)
            sum += (abs(d.x) + abs(d.y) + abs(d.z)) / 3
        }
        print(String(format: "[last light] worst %.1f, mean %.2f of 255", worst, sum / Double(reference.count)))
        #expect(worst < 5 && sum / Double(reference.count) < 1.2)
    }

    /// Its noise has the strength ffmpeg's `noise=alls=16` measures: 8.8 of 255.
    @Test func grainHasItsStrengthAtAnySize() async throws {
        let grey = { (_: Int, _: Int) in RGB(repeating: 0.5) }
        for (size, colour) in [(0.0, 100.0), (0, 0), (50, 0), (100, 100)] {
            let l = LookRender.look { $0.grain = 58; $0.grainSize = size; $0.grainColor = colour }
            let p = try await LookRender.render(l, width: 1080, height: 400, pixel: grey)
            let n = Double(p.px.count), mean = p.px.reduce(RGB(repeating: 0), +) / n
            let v = p.px.reduce(RGB(repeating: 0)) { $0 + ($1 - mean) * ($1 - mean) } / n
            for c in 0..<3 {
                #expect(abs(mean[c] - 0.5) < 0.003, "size \(size): brightness kept")
                #expect((0.030...0.038).contains(v[c].squareRoot()), "size \(size): spread \(v[c].squareRoot() * 255)")
            }
            if colour == 0 { #expect(p.px.allSatisfy { abs($0.x - $0.y) < 0.002 }, "grey grain") }
        }
    }

    /// The same picture at twice the size gets the same grain, corners and glow.
    @Test func filmFollowsThePictureNotItsPixels() async throws {
        let l = LookRender.look { $0.vignette = 80; $0.glow = 80; $0.glowThreshold = 40 }
        let a = try await LookRender.render(l, width: Self.w, height: Self.h, pixel: Self.scene)
        let b = try await LookRender.render(l, width: Self.w * 3, height: Self.h * 3) { Self.scene($0 / 3, $1 / 3) }
        for (x, y) in [(5, 5), (135, 120), (150, 120), (235, 120), (60, 300), (200, 450)] {
            #expect(close(a.at(x, y), b.at(x * 3 + 1, y * 3 + 1), 0.012), "\(x),\(y): \(a.at(x, y)) and \(b.at(x * 3 + 1, y * 3 + 1))")
        }
    }

    // MARK: curves

    @Test func aCurveRunsThroughItsPoints() async throws {
        let pts = [[0, 0.1], [0.4, 0.2], [0.7, 0.75], [1, 0.9]]
        let l = LookRender.look { $0.curves = ["all": pts] }
        let p = try await LookRender.render(l, width: 256, height: 4) { x, _ in RGB(repeating: Double(x) / 255) }
        for q in pts { #expect(abs(p.at(Int((q[0] * 255).rounded()), 2).x - q[1]) < 0.005, "at \(q[0])") }
        let red = LookRender.look { $0.curves = ["red": [[0, 0], [0.5, 0.7], [1, 1]]] }
        let r = try await LookRender.render(red, width: 256, height: 4) { x, _ in RGB(repeating: Double(x) / 255) }
        #expect(abs(r.at(128, 2).x - 0.7) < 0.006)
        #expect(abs(r.at(128, 2).y - 128.0 / 255) < 0.004, "the other channels stay")
        #expect(throws: EditorError.self) { try ToneCurve.checked([[0, 0], [0, 1]], "all") }
        #expect(throws: EditorError.self) { try ToneCurve.checked([[0, 0], [1, 1.2]], "all") }
        #expect(throws: EditorError.self) { try ToneCurve.checked([[0, 0], [1, 1]], "luma") }
    }

    // MARK: LUTs

    static func cube(_ n: Int, header: String = "", _ f: (RGB) -> RGB) -> Data {
        var s = "# made for a test\nTITLE \"test\"\n\(header)LUT_3D_SIZE \(n)\n"
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let c = f(RGB(Double(r), Double(g), Double(b)) / Double(n - 1))
            s += "\(c.x) \(c.y) \(c.z)\r\n"
        } } }
        return Data(s.utf8)
    }

    @Test func aTableIsReadAsColourProgramsReadIt() async throws {
        let f = { (c: RGB) in RGB(pow(c.x, 1.4) * 0.8 + 0.1 * c.y, 1 - c.y * c.z, c.z * c.x) }
        let cube = try ColourCube(Self.cube(9, f))
        #expect(cube.size == 9 && !cube.is1D)
        let l = LookRender.look { _ in }
        let n = try await LookRender.render(nil), p = try await LookRender.render(l, lut: cube)
        for i in p.px.indices {
            let want = cube[SIMD3<Float>(n.px[i])]
            guard close(p.px[i], RGB(want), 0.003) else { Issue.record("pixel \(i): \(p.px[i]) for \(want)"); break }
        }
        // On its points the table is exact.
        #expect(close(RGB(cube[[0.5, 0.25, 0.75]]), f(RGB(0.5, 0.25, 0.75)), 1e-5))
        // A table that changes nothing changes nothing, and half of one is half way.
        let same = try ColourCube(Self.cube(17) { $0 })
        let q = try await LookRender.render(l, lut: same)
        for i in q.px.indices where !close(q.px[i], n.px[i], 0.002) { Issue.record("pixel \(i) changed"); break }
        let half = try await LookRender.render(LookRender.look { $0.lutAmount = 50 }, lut: cube)
        for i in half.px.indices where !close(half.px[i], (n.px[i] + p.px[i]) / 2, 0.003) { Issue.record("pixel \(i) is not half way"); break }
    }

    @Test func tablesOfOtherKinds() async throws {
        // 1D, as a log curve would be, with more points than a texture is wide.
        let count = 4096
        var s = "LUT_1D_SIZE \(count)\n"
        for i in 0..<count { let v = pow(Double(i) / Double(count - 1), 2.2); s += "\(v) \(v / 2) 0.25\n" }
        let one = try ColourCube(Data(s.utf8))
        #expect(one.is1D && one.size == ColourCube.longest)
        let p = try await LookRender.render(LookRender.look { _ in }, width: 256, height: 4, pixel: { x, _ in RGB(repeating: Double(x) / 255) }, lut: one)
        for x in stride(from: 0, to: 256, by: 15) {
            let v = pow(Double(x) / 255, 2.2)
            #expect(close(p.at(x, 2), RGB(v, v / 2, 0.25), 0.002), "at \(x)")
        }
        // Written for other values than 0 to 1.
        let wide = try ColourCube(Self.cube(33, header: "DOMAIN_MIN -1 -1 -1\nDOMAIN_MAX 1 1 1\n") { $0 })
        #expect(close(RGB(wide[[0.5, 0, 1]]), RGB(0.75, 0.5, 1), 1e-4))
    }

    @Test(arguments: ["", "hello", "LUT_3D_SIZE 2\n0 0 0\n", "LUT_3D_SIZE 900\n", "0 0 0\nLUT_3D_SIZE 2\n", "LUT_3D_SIZE 2\n0 0\n",
                      "LUT_1D_SIZE 2\n0 0 0\n1 1 1\n2 2 2\n", "LUT_1D_SIZE 2\n0 0 nan\n1 1 1\n", "LUT_1D_SIZE 2\nLUT_3D_SIZE 2\n0 0 0\n1 1 1\n",
                      "LUT_1D_SIZE 2\nDOMAIN_MIN 1 1 1\nDOMAIN_MAX 0 0 0\n0 0 0\n1 1 1\n"])
    func aBrokenTableIsRefused(_ text: String) {
        #expect(throws: EditorError.self) { try ColourCube(Data(text.utf8)) }
    }

    // MARK: flat footage

    /// D-Log M by the published fit: 18 % grey is recorded at 0.41 and comes
    /// out as mid grey, black and white stay in reach, and nothing turns over.
    @Test func dLogMBecomesANormalPicture() async throws {
        let ramp = { (x: Int, _: Int) in RGB(repeating: Double(x) / 255) }
        let p = try await LookRender.render(nil, width: 256, height: 4, pixel: ramp) { $0.input = InputUniforms(kind: 1) }
        let g = (0..<256).map { p.at($0, 2).x }
        #expect(abs(g[104] - 0.41) < 0.02, "mid grey \(g[104])")
        #expect(g[10] < 0.01 && g[255] > 0.97, "black \(g[10]), white \(g[255])")
        for x in 1..<256 where g[x] < g[x - 1] - 0.0005 { Issue.record("darker at \(x)"); break }
        // Under a look too, and sharpening works on the picture, not the log.
        let l = try await LookRender.render(LookRender.slider("exposure", 0), width: 256, height: 4, pixel: ramp) { $0.input = InputUniforms(kind: 1) }
        #expect(abs(l.at(104, 2).x - g[104]) < 0.002)
    }

    /// Through the tools, as an agent does it: into the project, undone, kept
    /// in a profile, brought into another project, and copied with one.
    @Test func aTableTravelsWithItsLook() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-lut-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let editor = Editor(settings: try UserSettingsStore(directory: dir.appendingPathComponent("home")), prober: AVMediaProber())
        let tools = Dictionary(uniqueKeysWithValues: (ToolCatalog.all + LUTTools.make()).map { ($0.name, $0) })
        func call(_ name: String, _ args: [String: JSONValue]) async throws -> JSONValue { try await tools[name]!.call(editor, arguments: .object(args)) }
        func path(_ n: String) -> JSONValue { .string(dir.appendingPathComponent(n).path) }
        let cube = dir.appendingPathComponent("Warm film.cube")
        try Self.cube(5) { RGB($0.x, $0.y * 0.9, $0.z * 0.8) }.write(to: cube)

        _ = try await call("project.create", ["path": path("a"), "name": .string("a"), "preset": .string("reel")])
        var s = try await editor.requireSession()
        _ = try await call("look.create", ["id": .string("look_a"), "name": .string("warm"), "curves": .object(["blue": .array([.array([.number(0), .number(0.1)]), .array([.number(1), .number(0.9)])])])])
        _ = try await call("look.setLUT", ["look": .string("look_a"), "path": .string(cube.path)])
        let lut = try #require(await s.project.looks[0].lut)
        #expect(lut.name == "Warm film")
        #expect(CubeCache.shared.cube(lut, package: s.url) != nil)
        try await s.undo()
        #expect(await s.project.looks[0].lut == nil)
        try await s.redo()
        try Data("LUT_3D_SIZE 2\n0 0 0\n".utf8).write(to: cube)
        let before = await s.revision
        await #expect(throws: EditorError.self) { try await call("look.setLUT", ["look": .string("look_a"), "path": .string(cube.path)]) }
        #expect(await s.revision == before, "a broken table changes nothing")

        _ = try await call("look.saveProfile", ["look": .string("look_a")])
        _ = try await call("project.duplicate", ["path": path("copy")])
        _ = try await call("project.close", [:])
        _ = try await call("project.open", ["path": path("copy")])
        s = try await editor.requireSession()
        #expect(CubeCache.shared.cube(await s.project.looks[0].lut, package: s.url) != nil)
        #expect((try? ProjectFiles(package: s.url).read(lut.file)) != nil, "the copy holds the table itself")
        _ = try await call("project.close", [:])
        _ = try await call("project.create", ["path": path("b"), "name": .string("b"), "preset": .string("reel")])
        _ = try await call("look.loadProfile", ["name": .string("warm")])
        s = try await editor.requireSession()
        #expect(await s.project.looks[0].lut == lut)
        #expect(await s.project.looks[0].curves == ["blue": [[0, 0.1], [1, 0.9]]])
        #expect((try? ProjectFiles(package: s.url).read(lut.file)) != nil, "and so does a project the profile was loaded into")
        _ = try await call("look.loadProfile", ["name": .string("Last light")])
        #expect(await s.project.looks[1].glow == 70)
        await #expect(throws: EditorError.self) { try await call("look.deleteProfile", ["name": .string("Last light")]) }
        // A table that is gone stops an export instead of leaving the look out.
        try FileManager.default.removeItem(at: ProjectFiles(package: s.url).url(lut.file))
        var p = await s.project
        p.looks[0].lut?.file = String(repeating: "e", count: 64) + ".cube"
        #expect(throws: EditorError.self) { try p.checkLUTs(package: s.url) }
        try await editor.closeProject()
    }

    // MARK: ten bits

    /// A dark, slow ramp has more shades than 8 bits hold; they are all still
    /// there after the decoder, a look with curves, and an HEVC export.
    @Test func aRampKeepsItsTenBitsToTheFile() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-10bit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let source = dir.appendingPathComponent("ramp.mov")
        let (w, h) = (1024, 256)
        let writer = try AVAssetWriter(outputURL: source, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes422HQ, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let pb = LookRender.buffer(w, h, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
        CVPixelBufferLockBaseAddress(pb, [])
        for plane in 0..<2 {
            let row = CVPixelBufferGetBytesPerRowOfPlane(pb, plane) / 2, base = CVPixelBufferGetBaseAddressOfPlane(pb, plane)!.assumingMemoryBound(to: UInt16.self)
            for y in 0..<CVPixelBufferGetHeightOfPlane(pb, plane) { for x in 0..<w {
                base[y * row + x] = plane == 0 ? UInt16(64 + x * 876 / (w - 1)) << 6 : 512 << 6
            } }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        for i in 0..<15 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
            adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()

        var p = Project(id: "p", name: "ramp", settings: ProjectSettings(width: w, height: h, frameRate: .fps30, dynamicRange: .sdr))
        p.media = [MediaAsset(id: "ramp", path: source.path, name: "ramp", fingerprint: "1", info: try await AVMediaProber().probe(source))]
        var c = Clip(id: "c", asset: "ramp", start: .zero, duration: Time(seconds: 0.5), sourceStart: .zero, sourceDuration: Time(seconds: 0.5))
        c.look = "look_t"
        p.tracks = [Track(id: "main", kind: .main, name: "Main")]
        p.tracks[0].clips = [c]
        p.looks = [LookRender.look { $0.curves = ["all": [[0, 0.02], [0.5, 0.48], [1, 0.98]]]; $0.lutAmount = 100 }]
        let media = MediaContext(editor: Editor(settings: try UserSettingsStore(directory: dir.appendingPathComponent("home")), prober: AVMediaProber()))
        let preset = ExportPreset(width: w, height: h, frameRate: .fps30, dynamicRange: .sdr, videoCodec: .hevc, videoBitrateMbps: 40, container: .mov)
        let out = dir.appendingPathComponent("out.mov")
        _ = try await ExportEngine.run(project: p, revision: 1, preset: preset, options: ExportOptions(), to: out, media: media,
                                       cacheFolder: dir.appendingPathComponent("cache")) { _, _, _ in }
        let asset = AVURLAsset(url: out), track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange])
        reader.add(output)
        reader.startReading()
        let frame = try #require(output.copyNextSampleBuffer().flatMap(CMSampleBufferGetImageBuffer))
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        let row = CVPixelBufferGetBytesPerRowOfPlane(frame, 0) / 2, base = CVPixelBufferGetBaseAddressOfPlane(frame, 0)!.assumingMemoryBound(to: UInt16.self)
        let shades = Set((0..<w).map { base[128 * row + $0] >> 6 }).count
        print("[ten bits] \(shades) shades in the exported file; 8 bits hold 220")
        #expect(shades > 600)
    }

    // MARK: glow and covers

    @Test func whatACoverHidesDoesNotGlow() async throws {
        let lamp = { (x: Int, y: Int) in RGB(repeating: abs(x - 135) < 40 && abs(y - 240) < 40 ? 1 : 0.1) }
        let l = LookRender.look { $0.glow = 100; $0.glowThreshold = 50; $0.glowSize = 60 }
        let open = try await LookRender.render(l, width: Self.w, height: Self.h, pixel: lamp)
        #expect(open.at(135, 190).x > 0.2, "the lamp glows: \(open.at(135, 190).x)")
        let box = CoveredBox(box: Box(x: 0.5, y: 0.5, width: 0.4, height: 0.25), color: [0, 0, 0])
        let shut = try await LookRender.render(l, width: Self.w, height: Self.h, pixel: lamp) { $0.boxes = [box] }
        #expect(shut.at(135, 240).x == 0)
        for y in stride(from: 5, to: Self.h, by: 10) where abs(y - 240) > 62 {
            #expect(abs(shut.at(135, y).x - 0.1) < 0.004, "row \(y): \(shut.at(135, y).x)")
        }
    }

    /// Every film control with a table and curves on a 4K frame fits a 60 fps frame.
    @Test func timedGlowTableAndCurvesAt4K() async throws {
        let (w, h) = (3840, 2160)
        let look = LookRender.look { l in
            for s in Look.sliders { l[slider: s.name] = s.name == "lutAmount" ? 100 : s.range.lowerBound < 0 ? 40 : 30 }
            l.curves = ["red": [[0, 0.1], [1, 0.9]], "all": [[0, 0], [0.5, 0.6], [1, 1]]]
        }
        let pair = Unchecked((LookRender.buffer(w, h, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange), LookRender.buffer(w, h, kCVPixelFormatType_64RGBAHalf)))
        var layer = RenderLayer(transform: .identity, opacity: 1, sourceRotation: 0, look: LookUniforms(look, lut: try ColourCube(Self.cube(33) { $0 })))
        layer.input = InputUniforms(kind: 1)
        let made = layer
        func once() async throws {
            try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
                RenderGraph.shared.render([(pair.value.0, made)], into: pair.value.1, hdr: false) { e in
                    if let e { k.resume(throwing: e) } else { k.resume() }
                }
            }
        }
        try await once()
        let n = 30, t0 = Date()
        for _ in 0..<n { try await once() }
        let ms = Date().timeIntervalSince(t0) / Double(n) * 1000
        print(String(format: "[perf] 4K 10-bit frame with a log input, a LUT, curves, glow, grain and every slider: %.2f ms", ms))
        #expect(ms < 16.6)
    }
}
