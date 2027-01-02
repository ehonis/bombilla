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

    /// Two projects, each with a shot that waits: its first take is `first.mov`, its second `second.mov`.
    private func film(_ e: Editor, _ dir: URL, _ name: String, files: [String]) async throws -> EditorSession {
        let s = try await e.createProject(at: dir.appendingPathComponent(name).path, name: name, settings: ProjectSettings(width: 1080, height: 1920, frameRate: .fps30, dynamicRange: .sdr))
        let media = try ["first", "second"].map { n in
            let file = dir.appendingPathComponent(n + ".mov")
            if files.contains(n) { try Data("x".utf8).write(to: file) }
            return MediaAsset(id: EntityID(n), path: file.path, name: file.lastPathComponent, fingerprint: n,
                              info: MediaInfo(duration: Time(seconds: 10), video: VideoInfo(width: 1080, height: 1920, frameRate: 30, codec: "hvc1"), audio: nil))
        }
        try await s.apply([AddMedia(assets: media), AddCard(what: "Shot", id: "card"), AttachToCard(card: "card", media: "first", from: Time(seconds: 1), to: Time(seconds: 3)),
                           AttachToCard(card: "card", media: "second", from: Time(seconds: 4), to: Time(seconds: 5))])
        return s
    }

    private func first(_ s: EditorSession) async throws -> EntityID { try #require(await s.project.plan.first?.takes.first?.id) }

    private func editor(_ run: (Editor, URL) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-cut-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let e = Editor(settings: try UserSettingsStore(directory: dir), prober: NoProber())
        try await run(e, dir)
        try await e.closeProject()
    }

    /// The file that was looked at belongs to a take that is gone by then, and the next one is missing.
    @Test func aTakeThatChangedAfterTheLookIsNeverWhatGoesIn() async throws {
        try await editor { e, dir in
            let s = try await film(e, dir, "p", files: ["first"]), before = await s.project.tracks
            let shots = try await ShotsToCut.look(in: s)
            try await s.apply([DetachFromCard(card: "card", takes: [try await first(s)])])
            let revision = await s.revision
            #expect(try await shots.add(in: e) == nil)
            await #expect(throws: EditorError.self) { try await shots.add(in: e, ifRevision: revision) }
            #expect(await s.revision == revision)
            #expect(await s.project.tracks == before)
            // Looked at again, the take it has now is the missing one.
            let error = await #expect(throws: EditorError.self) { try await ShotsToCut.look(in: s) }
            #expect(error?.code == .notFound)
        }
    }

    /// What is reported is the take, the card and the clip that are in the cut.
    @Test func itTellsWhatReallyWentIn() async throws {
        try await editor { e, dir in
            let s = try await film(e, dir, "p", files: ["first", "second"])
            try await s.apply([DetachFromCard(card: "card", takes: [try await first(s)])])
            let r = try await call(e, "plan.addToCut"), clip = try #require(await s.project.tracks[0].clips.first)
            #expect(clip.asset == "second" && clip.card == "card")
            #expect(r["added"]?.arrayValue?.first?["media"] == .string("second") && r["added"]?.arrayValue?.first?["clip"] == .string(clip.id.raw))
        }
    }

    @Test func anotherProjectThatIsOpenByThenStaysAsItIs() async throws {
        try await editor { e, dir in
            let shots = try await ShotsToCut.look(in: try await film(e, dir, "one", files: ["first"]))
            let other = try await film(e, dir, "other", files: ["first"]), before = await other.project
            await #expect(throws: EditorError.self) { try await shots.add(in: e) }
            #expect(await other.project == before)
        }
    }

    /// Any tool called for one project does nothing in another.
    @Test func aToolForOneProjectDoesNothingInAnother() async throws {
        try await editor { e, dir in
            var mine = EditContext(author: .person)
            mine.session = try await film(e, dir, "one", files: ["first"])
            let other = try await film(e, dir, "other", files: ["first"]), before = await other.project
            await EditContext.$current.withValue(mine) {
                await #expect(throws: EditorError.self) { try await call(e, "plan.addToCut") }
            }
            #expect(await other.project == before)
        }
    }

    /// An agent that has not seen the newest state is told so, and a dry run changes nothing.
    @Test func anAgentWithAnOldPictureIsStillStopped() async throws {
        try await editor { e, dir in
            let s = try await film(e, dir, "p", files: ["first", "second"]), seen = await s.revision
            try await s.apply([DetachFromCard(card: "card", takes: [try await first(s)])])
            let before = await s.project
            try await EditContext.$current.withValue(EditContext(author: Author(kind: .agent, name: "Agent", id: "a"), seen: seen)) {
                let error = await #expect(throws: EditorError.self) { try await call(e, "plan.addToCut") }
                #expect(error?.code == .staleRevision)
                let r = try await call(e, "plan.addToCut", ["dryRun": .bool(true)])
                #expect(r["added"]?.arrayValue?.first?["media"] == .string("second"))
            }
            #expect(await s.project == before)
        }
    }
}
