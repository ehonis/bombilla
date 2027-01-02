import EditorCore
import Foundation
import Testing
@testable import EditorKit

func tempDir() -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-test-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

func seededProject() -> Project {
    var p = Project(id: "project_t", name: "t", settings: ProjectSettings(width: 1440, height: 2560, frameRate: .fps60, dynamicRange: .hlg))
    p.tracks = [Track(id: "main", kind: .main, name: "Main")]
    p.media = [MediaAsset(id: "cam", path: "/x/cam.mov", name: "cam.mov", fingerprint: "1",
                          info: MediaInfo(duration: Time(seconds: 3600),
                                          video: VideoInfo(width: 3840, height: 2160, frameRate: 60, codec: "hvc1"),
                                          audio: AudioInfo(sampleRate: 48000, channels: 2, codec: "aac")))]
    return p
}

/// 2,000 one-second clips with gaps of one frame, as one batch.
func manyClips(_ n: Int) -> [any EditorCommand] {
    (0..<n).map { i in
        AddClip(track: "main", asset: "cam", start: Time(seconds: Double(i) * 1.5),
                sourceStart: Time(seconds: Double(i)), sourceDuration: Time(seconds: 1))
    }
}

@Suite struct SessionTests {
    @Test func detachAndUndoAcrossPlanVersions() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try EditorSession.create(at: dir.appendingPathComponent("p.bombilla"), project: seededProject())
        try await s.apply([AddClip(track: "main", asset: "cam", sourceDuration: Time(seconds: 3), id: "a"),
                           AddCard(what: "Start", id: "card"), AttachToCard(card: "card", clips: ["a"]), AddVersion()])
        let id = await s.project.plan[0].takes[0].id
        try await s.apply([AttachToCard(card: "card", take: id, from: Time(seconds: 5), to: Time(seconds: 8))])
        let before = await s.project
        try await s.apply([DetachFromCard(card: "card", takes: [id])])
        #expect(await s.project.comparePlan().missing.count == 1)
        try await s.undo()
        #expect(await s.project == before)
        try await s.close()
    }

    @Test func undoRedoAndRevision() async throws {
        let url = tempDir().appendingPathComponent("p.bombilla")
        let s = try EditorSession.create(at: url, project: seededProject())
        try await s.apply([AddClip(track: "main", asset: "cam", sourceDuration: Time(seconds: 10), id: "a")])
        try await s.apply([SplitAt(time: Time(seconds: 4))])
        #expect(await s.project.tracks[0].clips.count == 2)
        #expect(await s.revision == 2)
        try await s.undo()
        #expect(await s.project.tracks[0].clips.count == 1)
        try await s.redo()
        #expect(await s.project.tracks[0].clips.count == 2)
        try await s.revert(to: 0)
        #expect(await s.project.tracks[0].clips.isEmpty)
        try await s.close()
    }

    /// A project file can say anything; what no command could have made is
    /// refused before a path or a size comes out of it.
    @Test func aProjectNoCommandCouldMakeDoesNotOpen() async throws {
        let digest = String(repeating: "a", count: 64)
        func layer(_ files: [String: String], rate: Double = 30) -> MediaAsset {
            MediaAsset(id: "layer_a", path: "", name: "a", fingerprint: "", info: MediaInfo(duration: Time(seconds: 1), video: VideoInfo(width: 64, height: 64, frameRate: rate, codec: "layer"), audio: nil),
                       kind: .layer, layer: CodeLayer(engine: .html, output: .frames, files: files, entry: "index.html"))
        }
        var bad: [Project] = Array(repeating: seededProject(), count: 7)
        bad[0].id = "../../../../Movies"
        bad[1].media[0].id = "../cam"
        bad[2].media.append(layer(["index.html": digest, "../home/.zshenv": digest]))
        bad[3].media.append(layer(["index.html": digest], rate: 1e300))
        bad[4].media.append(layer(["index.html": "../../secret"]))
        bad[5].tracks[0].clips = [Clip(id: "c", asset: "cam", start: Time(ticks: .max - 5), duration: Time(seconds: 1), sourceStart: .zero, sourceDuration: Time(seconds: 1))]
        func composition(_ id: EntityID) -> MediaAsset { MediaAsset(id: id, path: "hyperframes/x", name: "x", fingerprint: "", info: MediaInfo(duration: Time(seconds: 1), video: nil, audio: nil), kind: .hyperframes) }
        bad[6].media.append(composition("scenes/../../x"))
        for (i, p) in bad.enumerated() {
            let url = tempDir().appendingPathComponent("p\(i)")
            let s = try EditorSession.create(at: url, project: p)
            await s.abandonForTesting()
            await #expect(throws: EditorError.self, "project \(i)") { _ = try await EditorSession.open(at: url) }
        }
        let good = tempDir().appendingPathComponent("good")
        var p = seededProject()
        p.media.append(layer(["index.html": digest]))
        // Older projects could name a composition like this; a new one cannot be.
        p.media.append(composition("scenes/intro"))
        try await EditorSession.create(at: good, project: p).close()
        let s = try await EditorSession.open(at: good)
        await #expect(throws: EditorError.self) { try await s.apply([AddMedia(assets: [composition("scenes/end")])]) }
        try await s.apply([AddMedia(assets: [composition("end")])])
        try await s.close()
        try await EditorSession.open(at: good).close()
    }

    /// A stored file is trusted by its name only as long as it is what the name says.
    @Test func aDamagedStoredFileIsReplaced() throws {
        let files = ProjectFiles(package: tempDir()), data = Data("library".utf8)
        let name = try files.store(data, as: "lib.js")
        try Data("other".utf8).write(to: files.url(name))
        #expect(throws: EditorError.self) { try files.read(name) }
        #expect(try files.store(data, as: "lib.js") == name)
        #expect(try files.read(name) == data)
        #expect(throws: EditorError.self) { try files.write(["../out.js": name], to: tempDir().appendingPathComponent("in")) }
    }

    @Test func staleRevisionAndDryRunChangeNothing() async throws {
        let s = try EditorSession.create(at: tempDir().appendingPathComponent("p"), project: seededProject())
        let r = try await s.apply([AddClip(track: "main", asset: "cam", sourceDuration: Time(seconds: 10))], dryRun: true)
        #expect(r.dryRun && r.applied.count == 1)
        #expect(await s.revision == 0)
        await #expect(throws: EditorError.self) {
            try await s.apply([AddClip(track: "main", asset: "cam")], ifRevision: 5)
        }
        try await s.close()
    }

    @Test func aFailingBatchAppliesNothing() async throws {
        let s = try EditorSession.create(at: tempDir().appendingPathComponent("p"), project: seededProject())
        await #expect(throws: EditorError.self) {
            try await s.apply([AddClip(track: "main", asset: "cam", sourceDuration: Time(seconds: 10)),
                               AddClip(track: "main", asset: "nope")])
        }
        #expect(await s.revision == 0)
        #expect(await s.project.tracks[0].clips.isEmpty)
        try await s.close()
    }

    @Test func crashRecoveryReplaysTheJournal() async throws {
        let url = tempDir().appendingPathComponent("p.bombilla")
        let s = try EditorSession.create(at: url, project: seededProject())
        try await s.apply(manyClips(50))
        try await s.apply([SplitAt(time: Time(seconds: 0.5))])
        try await s.apply([RemoveClips(ids: [await s.project.tracks[0].clips[3].id])])
        try await s.undo()
        let expected = await s.project
        await s.abandonForTesting()   // no snapshot: as if the process were killed

        let reopened = try await EditorSession.open(at: url)
        #expect(await reopened.project == expected)
        #expect(await reopened.revision == 4)
        #expect(await reopened.canRedo)
        try await reopened.redo()
        try await reopened.close()
    }

    @Test func aTornLastJournalLineIsDropped() async throws {
        let url = tempDir().appendingPathComponent("p.bombilla")
        let s = try EditorSession.create(at: url, project: seededProject())
        try await s.apply([AddClip(track: "main", asset: "cam", sourceDuration: Time(seconds: 10))])
        await s.abandonForTesting()
        let journal = url.appendingPathComponent("journal.jsonl")
        let h = try FileHandle(forWritingTo: journal)
        h.seekToEndOfFile()
        h.write(Data("{\"revision\":2,\"op\":\"app".utf8))   // a write cut short
        try h.close()
        let r = try await EditorSession.open(at: url)
        #expect(await r.revision == 1)
        try await r.close()
    }

    @Test func aSecondProcessCannotOpenTheSameProject() async throws {
        let url = tempDir().appendingPathComponent("p.bombilla")
        let s = try EditorSession.create(at: url, project: seededProject())
        await #expect(throws: EditorError.self) { _ = try await EditorSession.open(at: url) }
        try await s.close()
    }

    @Test func timedPerformanceOnA2000ClipTimeline() async throws {
        let url = tempDir().appendingPathComponent("p.bombilla")
        let s = try EditorSession.create(at: url, project: seededProject())
        let clock = ContinuousClock()

        let build = try await clock.measure { try await s.apply(manyClips(2000)) }
        #expect(await s.project.tracks[0].clips.count == 2000)

        let one = try await clock.measure { try await s.apply([SplitAt(time: Time(seconds: 1500.5))]) }

        let splits: [any EditorCommand] = (0..<500).map { SplitAt(time: Time(seconds: Double($0) * 3 + 0.5)) }
        let batch = try await clock.measure { try await s.apply(splits) }

        try await s.close()
        let open = try await clock.measure {
            let r = try await EditorSession.open(at: url)
            try await r.close()
        }
        print("2,000-clip batch \(build), one command \(one), 500-command batch \(batch), open \(open)")
        #expect(one < .milliseconds(16))
        #expect(batch < .milliseconds(250))
        #expect(open < .seconds(1))
    }
}

#if DEBUG
extension SessionTests {
    /// The checks of the window undo their steps also in a film closed under them.
    @Test func aClosedProjectTakenUpAgainCanStillUndo() async throws {
        let dir = tempDir(), url = dir.appendingPathComponent("p.bombilla")
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try EditorSession.create(at: url, project: seededProject())
        try await s.apply([AddClip(track: "main", asset: "cam", sourceDuration: Time(seconds: 3), id: "a")])
        let before = await s.project
        try await s.apply([CreateLook(name: "X", id: "look_x")])
        #expect(await s.undoRevision == 2)
        try await s.close()
        try await s.reopen()
        await #expect(throws: EditorError.self) { _ = try await EditorSession.open(at: url) }
        try await s.undo()
        #expect(await s.undoRevision == 1)
        try await s.close()
        let again = try await EditorSession.open(at: url)
        #expect(await again.project == before)
        // Somebody went on with it: not ours to take up.
        try await again.apply([CreateLook(name: "Y", id: "look_y")])
        try await again.close()
        await #expect(throws: EditorError.self) { try await s.reopen() }
    }
}
#endif

@Suite struct JobTests {
    /// Two of a kind at once: whoever started one is told that one's id, and
    /// an error keeps its code.
    @Test func whoStartsAJobIsToldItsId() async throws {
        let jobs = JobCenter(), (told, say) = AsyncStream<String>.makeStream()
        let other = await jobs.start("face.check") { _ in .null }
        let mine = await JobCenter.$onStart.withValue({ say.yield($0) }) {
            await jobs.start("face.check") { _ in throw EditorError(.notFound, "no face") }
        }
        _ = await jobs.start("face.check") { _ in .null }
        say.finish()
        var ids: [String] = []
        for await id in told { ids.append(id) }
        #expect(ids == [mine] && mine != other)
        for _ in 0..<200 where await jobs.list().first(where: { $0.id == mine })?.state == .running { try await Task.sleep(nanoseconds: 10_000_000) }
        let end = await jobs.list().first { $0.id == mine }
        #expect(end?.state == .failed && end?.code == .notFound)
    }

    @Test func aFailureLosesItsToolName() {
        #expect(EditorError.words(of: EditorError(.locked, "command 2 (look.assign): track “B-roll” is locked")) == "Track “B-roll” is locked")
        #expect(EditorError.words(of: EditorError(.locked, "track “B-roll” is locked")) == "Track “B-roll” is locked")
    }
}
