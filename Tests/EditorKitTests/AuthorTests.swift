import EditorCore
import Foundation
import Testing
@testable import EditorKit

/// The person and agents editing one project: whose undo is whose, and what
/// an agent may not do blindly.
@Suite struct AuthorTests {
    static func agent(_ name: String, seen: Int? = nil) -> EditContext {
        EditContext(author: Author(kind: .agent, name: name, id: name), seen: seen)
    }

    /// Three clips on the main track: a 0-2 s, b 2-4 s, c 4-6 s.
    static func session(_ url: URL) async throws -> EditorSession {
        let s = try EditorSession.create(at: url, project: seededProject())
        try await s.apply(["a", "b", "c"].enumerated().map { i, id in
            AddClip(track: "main", asset: "cam", start: Time(seconds: Double(i * 2)), sourceStart: Time(seconds: 100),
                    sourceDuration: Time(seconds: 2), id: EntityID(id))
        })
        return s
    }

    @Test func windowSeesOnlyTheLastAgentsOwnSteps() async throws {
        let s = try await Self.session(tempDir().appendingPathComponent("p"))
        let seen = await s.revision
        try await EditContext.$current.withValue(Self.agent("one")) {
            _ = try await s.apply([SetClipAudio(ids: ["b"], gainDB: -1)])
        }
        try await s.apply([SetClipAudio(ids: ["a"], gainDB: -2)])
        try await EditContext.$current.withValue(Self.agent("two")) {
            await s.beginRun("Levels")
            _ = try await s.apply([SetClipAudio(ids: ["c"], gainDB: -3)])
            _ = try await s.apply([SetClipAudio(ids: ["b"], gainDB: -4)])
        }
        let state = await s.windowState(since: seen)
        #expect(state.run?.agent == "two" && state.run?.clips == ["c", "b"])
        #expect(state.edits.map { $0.record.agent } == ["two", "two"])
        #expect(state.edits.map { ChangeSpot(from: $0.before, to: $0.after)?.clips } == [["c"], ["b"]])
        #expect(state.edits.last?.after == state.project && state.last?.revision == state.revision)
        try await s.undo()
        let undone = await s.windowState(since: seen)
        #expect(undone.run == nil && undone.edits.isEmpty && undone.last?.by == .person)
        try await s.close()
    }

    @Test func anAgentsReorderCanBeUndoneAndRedone() async throws {
        let s = try await Self.session(tempDir().appendingPathComponent("p"))
        try await EditContext.$current.withValue(Self.agent("one")) {
            let rev = try await s.apply([ReorderClips(ids: ["c"], before: "a")]).revision
            #expect(await s.windowState(since: rev - 1).run?.clips == ["c"])
            let undo = try await s.undo()
            #expect(await s.windowState(since: rev).run == nil)
            try await s.redo()
            let state = await s.windowState(since: undo)
            let edit = try #require(state.edits.last)
            #expect(edit.record.op == .redo && state.run?.clips == ["c"])
            #expect(ChangeSpot(from: edit.before, to: edit.after) == ChangeSpot(time: .zero, clips: ["c"]))
        }
        try await s.close()
    }

    @Test func handAndAgentEditsUndoInOrder() async throws {
        let s = try await Self.session(tempDir().appendingPathComponent("p"))
        var states = [await s.project]
        try await s.apply([TrimClip(id: "a", edge: .end, by: Time(seconds: 1), mode: .ripple)])
        states.append(await s.project)
        try await EditContext.$current.withValue(Self.agent("one")) {
            _ = try await s.apply([SetClipAudio(ids: ["b"], gainDB: -3)])
            _ = try await s.apply([RemoveClips(ids: ["c"])])
        }
        let run = try #require(await s.agentRun())
        #expect(run.agent == "one" && run.steps == 2 && run.clips == ["b"] && run.removed == 1)
        states.append(await s.project)
        try await s.apply([TrimClip(id: "a", edge: .end, by: Time(seconds: -0.5), mode: .ripple)])
        #expect(await s.agentRun() == nil, "the person went on: nothing to mark")
        states.append(await s.project)
        for want in states.dropLast().reversed() {
            try await s.undo(whole: true)
            #expect(await s.project == want)
        }
        for want in states.dropFirst() {
            try await s.redo(whole: true)
            #expect(await s.project == want)
        }
        try await s.close()
    }

    @Test func anAnnouncedRunStartsAnew() async throws {
        let s = try await Self.session(tempDir().appendingPathComponent("p"))
        try await EditContext.$current.withValue(Self.agent("one")) {
            _ = try await s.apply([SetClipAudio(ids: ["a"], gainDB: -1)])
            await s.beginRun("quieter")
            _ = try await s.apply([SetClipAudio(ids: ["b"], gainDB: -2)])
            _ = try await s.apply([SetClipAudio(ids: ["c"], gainDB: -3)])
        }
        #expect(await s.agentRun()?.title == "quieter")
        try await s.undo(whole: true)
        #expect(await s.project.tracks[0].clips.map(\.gainDB) == [-1, 0, 0])
        try await s.close()
    }

    @Test func takingBackItsOwnStepKeepsTheRun() async throws {
        let s = try await Self.session(tempDir().appendingPathComponent("p"))
        let before = await s.project
        try await EditContext.$current.withValue(Self.agent("one")) {
            await s.beginRun("tighten")
            for gain in [-1.0, -2, -3] {
                _ = try await s.apply([SetClipAudio(ids: ["a"], gainDB: gain)])
                try await s.undo()
            }
            _ = try await s.apply([SetClipAudio(ids: ["a"], gainDB: -4)])
            _ = try await s.apply([SetClipAudio(ids: ["b"], gainDB: -5)])
            try await s.undo()
            _ = try await s.apply([SetClipAudio(ids: ["c"], gainDB: -6)])
        }
        let run = try #require(await s.agentRun())
        #expect(run.title == "tighten" && run.steps == 2 && run.clips == ["a", "c"])
        try await s.undo(whole: true)
        #expect(await s.project == before)
        // The person took the run back: what the agent does next is a new one.
        try await EditContext.$current.withValue(Self.agent("one")) { _ = try await s.apply([SetClipAudio(ids: ["a"], gainDB: -7)]) }
        #expect(await s.agentRun()?.title == nil)
        try await s.close()
    }

    @Test func twoAgentsDoNotShareARun() async throws {
        let s = try await Self.session(tempDir().appendingPathComponent("p"))
        for (name, clip) in [("one", "a"), ("two", "b")] {
            try await EditContext.$current.withValue(Self.agent(name)) { _ = try await s.apply([SetClipAudio(ids: [EntityID(clip)], gainDB: -6)]) }
        }
        try await s.undo(whole: true)
        #expect(await s.project.tracks[0].clips.map(\.gainDB) == [-6, 0, 0])
        try await s.close()
    }

    @Test func anAgentThatMissedAnEditIsStopped() async throws {
        let s = try await Self.session(tempDir().appendingPathComponent("p"))
        let seen = await s.revision
        try await s.apply([TrimClip(id: "b", edge: .end, by: Time(seconds: -1), mode: .ripple)])   // the person
        let before = await s.project
        try await EditContext.$current.withValue(Self.agent("one", seen: seen)) {
            let e = await #expect(throws: EditorError.self) { try await s.apply([RemoveClips(ids: ["b"])]) }
            #expect(e?.code == .staleRevision && e?.message.contains("clip.trim") == true, "\(String(describing: e))")
            await #expect(throws: EditorError.self) { try await s.undo() }
            #expect(await s.unseen().count == 1)
        }
        #expect(await s.project == before)
        // Having looked, or knowing the revision, it may.
        try await EditContext.$current.withValue(Self.agent("one", seen: await s.revision)) { _ = try await s.apply([RemoveClips(ids: ["b"])]) }
        #expect(await s.project.tracks[0].clips.count == 2)
        try await s.close()
    }

    @Test func aRunSurvivesAReopen() async throws {
        let url = tempDir().appendingPathComponent("p.bombilla")
        let s = try await Self.session(url)
        let before = await s.project
        try await EditContext.$current.withValue(Self.agent("one")) {
            _ = try await s.apply([SetClipAudio(ids: ["a"], gainDB: -1)])
            _ = try await s.apply([SetClipAudio(ids: ["b"], gainDB: -2)])
        }
        await s.abandonForTesting()
        let again = try await EditorSession.open(at: url)
        #expect(await again.agentRun()?.steps == 2)
        try await again.undo(whole: true)
        #expect(await again.project == before)
        try await again.close()
    }

    /// A copy of a project has the same ids, so what is meant for the first would fit it.
    @Test func whatIsMeantForOneProjectNeverGoesIntoAnother() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let editor = Editor(settings: try UserSettingsStore(directory: dir.appendingPathComponent("home")), prober: NoProbe())
        let first = try EditorSession.create(at: dir.appendingPathComponent("first.bombilla"), project: seededProject())
        let copy = try EditorSession.create(at: dir.appendingPathComponent("copy.bombilla"), project: seededProject())
        let tool = try #require(ToolCatalog.named("look.create")), args = JSONValue.object(["name": .string("Morning")])
        var context = EditContext(author: .person)
        context.session = first
        await editor.adoptForTesting(copy)
        await #expect(throws: EditorError.self) { try await EditContext.$current.withValue(context) { try await tool.call(editor, arguments: args) } }
        let untouched = (await copy.revision, await first.revision)
        #expect(untouched == (0, 0))
        await editor.adoptForTesting(first)
        _ = try await EditContext.$current.withValue(context) { try await tool.call(editor, arguments: args) }
        let after = (await copy.revision, await first.revision)
        #expect(after == (0, 1))
    }
}

private struct NoProbe: MediaProber {
    func probe(_ url: URL) async throws -> MediaInfo { throw EditorError.invalid("no media here") }
}
