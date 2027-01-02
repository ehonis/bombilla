import EditorCore
import EditorKit
import Foundation
import Testing

@Suite struct ShotsToCutToolTests {
    private func call(_ e: Editor, _ name: String, _ args: [String: JSONValue] = [:]) async throws -> JSONValue {
        try await #require(ToolCatalog.named(name)).call(e, arguments: .object(args))
    }

    @Test func missingFilesAreLeftOutAndNamed() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-cut-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let e = Editor(settings: try UserSettingsStore(directory: dir), prober: NoProber())
        let session = try await e.createProject(at: dir.appendingPathComponent("p").path, name: "p", settings: ProjectSettings(width: 1080, height: 1920, frameRate: .fps30, dynamicRange: .sdr))
        await #expect(throws: EditorError.self) { try await call(e, "plan.addToCut") }
        var media: [MediaAsset] = []
        for n in ["Pour", "Ridge", "Bell"] {
            let file = dir.appendingPathComponent(n + ".mov")
            if n != "Ridge" { try Data("x".utf8).write(to: file) }
            media.append(MediaAsset(id: EntityID(n), path: file.path, name: file.lastPathComponent, fingerprint: n,
                                    info: MediaInfo(duration: Time(seconds: 10), video: VideoInfo(width: 1080, height: 1920, frameRate: 30, codec: "hvc1"), audio: nil)))
        }
        try await session.apply([AddMedia(assets: media)] + ["Pour", "Ridge", "Bell"].flatMap { n -> [any EditorCommand] in
            [AddCard(what: n, id: EntityID("card" + n)), AttachToCard(card: EntityID("card" + n), media: EntityID(n), from: Time(seconds: 1), to: Time(seconds: 3))]
        })
        let before = await session.project, revision = await session.revision

        let plan = try await call(e, "plan.addToCut", ["dryRun": .bool(true)])
        #expect(plan["added"]?.arrayValue?.count == 2 && plan["leftOut"]?.arrayValue?.first?["name"] == .string("Ridge.mov"))
        #expect(await session.project == before)

        let r = try await call(e, "plan.addToCut")
        #expect(r["added"]?.arrayValue?.compactMap { $0["card"]?.stringValue } == ["cardPour", "cardBell"])
        #expect(r["leftOut"]?.arrayValue?.compactMap { $0["card"]?.stringValue } == ["cardRidge"])
        #expect(await session.revision == revision + 1)
        #expect(await session.project.tracks[0].clips.map(\.card) == ["cardPour", "cardBell"])

        // Nothing left that could go in, and the message names the file.
        let error = await #expect(throws: EditorError.self) { try await call(e, "plan.addToCut") }
        #expect(error?.message.contains("Ridge.mov") == true)
        _ = try await call(e, "history.undo")
        #expect(await session.project == before)
        try await e.closeProject()
    }
}
