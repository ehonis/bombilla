import CoreGraphics
import EditorCore
import EditorKit
import Foundation
import ImageIO
@testable import MediaEngine
import Testing

/// What the tools behind the Clip panel tell about why they can't work, so
/// that the panel doesn't have to guess.
@MainActor
@Suite struct PanelCauseTests {
    private func bench() async throws -> (EditorRuntime, EditorSession, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-cause-\(UUID().uuidString)")
        let r = EditorRuntime(settings: try UserSettingsStore(directory: dir.appendingPathComponent("home")))
        let s = try await r.editor.createProject(at: dir.appendingPathComponent("p").path, name: "p", settings: ProjectSettings(width: 360, height: 640, frameRate: .fps30, dynamicRange: .sdr))
        return (r, s, dir)
    }

    private func call(_ r: EditorRuntime, _ name: String, _ args: [String: JSONValue]) async throws -> JSONValue {
        try await #require(r.tool(name)).call(r.editor, arguments: .object(args))
    }

    @Test func masksThatAreMissingAndMasksThatDoNotFitAreToldApart() async throws {
        let (r, s, dir) = try await bench()
        defer { try? FileManager.default.removeItem(at: dir) }
        let video = VideoInfo(width: 1920, height: 1080, frameRate: 30, codec: "hvc1")
        let cam = MediaAsset(id: "cam", path: "/x/cam.mov", name: "cam.mov", fingerprint: "1", info: MediaInfo(duration: Time(seconds: 4), video: video, audio: nil))
        let main = try #require(await s.project.tracks.first).id
        try await s.apply([AddMedia(assets: [cam]), AddClip(track: main, asset: "cam", sourceDuration: Time(seconds: 2), id: "a"), SetMediaMatte(id: "cam", source: "imported")])
        func status() async throws -> JSONValue? { try await call(r, "matte.status", ["id": .string("cam")])["mattes"]?.arrayValue?.first }
        #expect(try await status()?["problemCode"]?.stringValue == "not_found")

        let folder = MatteStore.importFolder(package: s.url, asset: "cam")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func mask(_ width: Int, _ height: Int) throws {
            let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
            let out = try #require(CGImageDestinationCreateWithURL(folder.appendingPathComponent("0.png") as CFURL, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(out, try #require(ctx.makeImage()), nil)
            #expect(CGImageDestinationFinalize(out))
        }
        try mask(320, 240)
        #expect(try await status()?["problemCode"]?.stringValue == "invalid")
        try mask(320, 180)
        let fits = try await status()
        #expect(fits?["problem"] == nil && fits?["chunks"]?.arrayValue?.isEmpty == false)
    }

    @Test func whatACheckerWroteHasNothingMeantForATerminal() {
        #expect(HyperFramesTools.plain("\u{1B}[?25l\u{1B}[1;31m2 errors\u{1B}[0m\u{1B}[?25h") == "2 errors")
    }

    @Test func aMacWithoutHyperFramesIsNoFaultOfThePage() async throws {
        let (r, _, dir) = try await bench()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try await call(r, "hf.create", ["name": .string("Page"), "duration": .number(1), "id": .string("hf_page")])
        try r.editor.settings.update { $0.hyperframes.command = [] }
        await #expect { _ = try await call(r, "hf.check", ["id": .string("hf_page")]) } throws: { ($0 as? EditorError)?.message.contains("command is empty") == true }
        try r.editor.settings.update { $0.hyperframes.command = ["bombilla-no-such-program"] }
        let gone = try await call(r, "hf.check", ["id": .string("hf_page")])
        #expect(gone["status"]?.doubleValue == 127 && gone["ok"]?.boolValue == false)
    }
}
