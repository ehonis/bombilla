import EditorCore
import Foundation
import Testing
@testable import EditorKit

/// What follows a shot, through the session: one step, its undo, and the journal.
@Suite struct FollowSessionTests {
    private func s(_ n: Double) -> Time { Time(seconds: n) }

    /// a 0-4, b 4-8, c 8-12 on Main; t at 5 and a marker at 5 over b.
    private func open(_ url: URL) async throws -> EditorSession {
        let session = try EditorSession.create(at: url, project: seededProject())
        try await session.apply([AddClip(track: "main", asset: "cam", sourceStart: s(10), sourceDuration: s(4), id: "a"),
                                 AddClip(track: "main", asset: "cam", sourceStart: s(20), sourceDuration: s(4), id: "b"),
                                 AddClip(track: "main", asset: "cam", sourceStart: s(30), sourceDuration: s(4), id: "c"),
                                 AddTrack(kind: .overlay, id: "over"),
                                 AddClip(track: "over", asset: "cam", start: s(5), sourceDuration: s(1), id: "t"),
                                 AddMarker(time: s(5), name: "hit", id: "hit")])
        return session
    }

    @Test func aGestureOfTwoCommandsIsOneStep() async throws {
        let dir = tempDir(), url = dir.appendingPathComponent("p.bombilla")
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = try await open(url), before = await session.project
        let nudge = try HandEdit.nudge(["b", "t"], frames: 1, in: before).commands
        #expect(nudge.count == 2)
        try await EditContext.$current.withValue(EditContext(author: .person, follows: true)) { _ = try await session.apply(nudge) }
        let after = await session.project, frame = s(1.0 / 60)
        #expect(after.tracks[1].clips[0].start == s(5) + frame && after.markers[0].time == s(5) + frame && after.tracks[0].clips[1].start == s(4) + frame)
        try await session.undo()
        #expect(await session.project == before)
        try await session.redo()
        #expect(await session.project == after)
        await session.abandonForTesting()
        let reopened = try await EditorSession.open(at: url)
        #expect(await reopened.project == after)
        try await reopened.close()
    }

    /// A journal holds what was decided then. Today's rule may say something else, and is not asked.
    @Test func aReopenTakesTheStartsTheJournalHas() async throws {
        let dir = tempDir(), url = dir.appendingPathComponent("p.bombilla")
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = try await open(url)
        try await EditContext.$current.withValue(EditContext(author: .person, follows: true)) { _ = try await session.apply([RemoveClips(ids: ["a"])]) }
        #expect(await session.project.tracks[1].clips[0].start == s(1))
        await session.abandonForTesting()
        let journal = url.appendingPathComponent("journal.jsonl"), text = try String(contentsOf: journal, encoding: .utf8)
        let other = text.replacingOccurrences(of: #""clips":{"t":1}"#, with: #""clips":{"t":2.5}"#).replacingOccurrences(of: #""markers":{"hit":1}"#, with: #""markers":{"hit":3}"#)
        #expect(other != text)
        try other.write(to: journal, atomically: true, encoding: .utf8)
        let reopened = try await EditorSession.open(at: url)
        #expect(await reopened.project.tracks[1].clips[0].start == s(2.5))
        #expect(await reopened.project.markers[0].time == s(3))
        try await reopened.close()
    }

    @Test func aBatchTakesFollowAsTrueOrFalseOnly() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = try await open(dir.appendingPathComponent("p.bombilla")), before = await session.project
        func batch(_ follow: JSONValue) -> [StoredCommand] { [StoredCommand(name: "clip.remove", args: .object(["ids": .array([.string("a")]), "follow": follow]))] }
        let e = await #expect(throws: EditorError.self) { try await session.applyStored(batch(.object(["on": .bool(false), "clips": .object(["t": .number(11)])]))) }
        #expect(e?.message.contains("true or false") == true)
        #expect(await session.project == before)
        _ = try await session.applyStored(batch(.bool(true)))
        #expect(await session.project.tracks[1].clips[0].start == s(1))
        try await session.close()
    }
}
