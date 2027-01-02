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

    private var person: EditContext { EditContext(author: .person, follows: true) }

    /// A key and a click are done a moment later. By then another film can be open.
    @Test func anEditForAnotherFilmChangesNothing() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        // Two films with clips and tracks of the same ids, as a copy of a project has.
        let one = try await open(dir.appendingPathComponent("one.bombilla")), two = try await open(dir.appendingPathComponent("two.bombilla"))
        let seen = EditContext.Film(one, await one.project), before = await two.project
        var mine = person
        mine.film = seen
        await EditContext.$current.withValue(mine) {
            let e = await #expect(throws: EditorError.self) { try await two.apply([RemoveClips(ids: ["a"])]) }
            #expect(e?.message == "Another project is open now, so nothing was changed")
            await #expect(throws: EditorError.self) { try await two.undo() }
            _ = try? await one.apply([RemoveClips(ids: ["a"])])
        }
        #expect(await two.project == before)
        #expect(await one.project.tracks[0].clips.count == 2)
        // The same project in another version, which has the same clips.
        try await one.undo()
        try await one.apply([AddVersion(name: "Short")])
        let short = await one.project
        #expect(short.openCut != seen.version)
        await EditContext.$current.withValue(mine) {
            let e = await #expect(throws: EditorError.self) { try await one.apply([RemoveClips(ids: ["a"])]) }
            #expect(e?.message == "Another version is open now, so nothing was changed")
        }
        #expect(await one.project == short)
        // An agent's edit is for whichever is open.
        try await one.apply([RemoveClips(ids: ["a"])])
        try await one.close()
        try await two.close()
    }

    /// B7a: with one version left the list is empty again, as it was before there were any. It is still another film,
    /// and the one that was left is still itself.
    @Test func theVersionThatIsLeftIsNotTheFilmFromBefore() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try await open(dir.appendingPathComponent("one.bombilla"))
        var before = person, ofB = person
        before.film = EditContext.Film(s, await s.project)
        try await s.apply([AddVersion(name: "B")])
        let both = await s.project
        ofB.film = EditContext.Film(s, both)
        try await s.apply([RemoveVersion(id: both.versions[0].id)])
        let left = await s.project
        #expect(left.version == nil && left.tracks[0].clips.count > 1)
        await EditContext.$current.withValue(before) {
            let e = await #expect(throws: EditorError.self) { try await s.apply([RemoveClips(ids: ["a"])]) }
            #expect(e?.message == "Another version is open now, so nothing was changed")
        }
        #expect(await s.project == left)
        try await EditContext.$current.withValue(ofB) { try await s.apply([RemoveClips(ids: ["a"])]) }
        #expect(await s.project != left)
        try await s.close()
    }

    /// B7c: an edit held for a version doesn't land on a later one with its id.
    @Test(arguments: [false, true]) func anEditForAVersionIsNotForTheNextWithItsId(undone: Bool) async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try await open(dir.appendingPathComponent("one.bombilla"))
        try await s.apply([AddVersion(id: "chosen")])
        let first = await s.project
        var held = person
        held.film = EditContext.Film(s, first)
        if undone { try await s.undo() } else { try await s.apply([SwitchVersion(id: first.versions[0].id), RemoveVersion(id: "chosen")]) }
        try await s.apply([AddVersion(name: "Different", id: "chosen")])
        let second = await s.project
        #expect(second.version == "chosen")
        await EditContext.$current.withValue(held) {
            let e = await #expect(throws: EditorError.self) { try await s.apply([RemoveClips(ids: ["a"])]) }
            #expect(e?.message == "Another version is open now, so nothing was changed")
        }
        #expect(await s.project == second)
        // Undone and done again it is the same one.
        held.film = EditContext.Film(s, second)
        try await s.undo()
        try await s.redo()
        try await EditContext.$current.withValue(held) { try await s.apply([RemoveClips(ids: ["a"])]) }
        #expect(await s.project != second)
        try await s.close()
    }

    /// What a key with a batch of its own runs (`runBinding`): without the
    /// switch's word, as from an agent.
    @Test(arguments: [
        #"[{"name":"timeline.split","args":{"time":5.5,"tracks":["over"]}},{"name":"clip.remove","args":{"ids":["a"]}}]"#,
        #"[{"name":"clip.detachAudio","args":{"ids":["b"]}},{"name":"clip.remove","args":{"ids":["a"]}}]"#,
        #"[{"name":"clip.copyTo","args":{"ids":["t"],"start":7}},{"name":"clip.add","args":{"track":"main","asset":"cam","sourceDuration":1}}]"#,
        #"[{"name":"clip.remove","args":{"ids":["prior"],"ripple":true}},{"name":"clip.remove","args":{"ids":["a"]}}]"#,
        #"[{"name":"clip.remove","args":{"ids":["a"],"follow":false}},{"name":"clip.add","args":{"track":"main","asset":"cam","sourceDuration":1}}]"#,
        #"[{"name":"clip.remove","args":{"ids":["a"],"follow":true}},{"name":"timeline.split","args":{"time":1.5,"tracks":["over"]}}]"#,
    ])
    func aBatchOnAKeyIsTheAgentsBatch(_ batch: String) async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        func film(_ name: String, _ who: EditContext) async throws -> (Project, Project, Project) {
            let session = try await open(dir.appendingPathComponent(name))
            try await session.apply([AddClip(track: "over", asset: "cam", start: s(1), sourceDuration: s(2), id: "prior")])
            let before = await session.project
            let commands = try JSONDecoder().decode([JSONValue].self, from: Data(batch.utf8)).map { StoredCommand(name: $0["name"]!.stringValue!, args: $0["args"]!) }
            _ = try await EditContext.$current.withValue(who) { try await session.applyStored(commands) }
            let after = await session.project
            try await session.undo()
            let back = await session.project
            try await session.close()
            return (before, after, back)
        }
        let agent = try await film("agent.bombilla", EditContext(author: Author(kind: .agent, id: "x"))), key = try await film("key.bombilla", EditContext(author: .person))
        func spans(_ p: Project) -> [[TimeRange]] { p.tracks.map { $0.clips.map(\.range) } }
        #expect(spans(agent.1) == spans(key.1) && agent.1.markers.map(\.time) == key.1.markers.map(\.time))
        for t in key.1.tracks { for (a, b) in zip(t.clips, t.clips.dropFirst()) { #expect(a.end <= b.start, "\(a.id) over \(b.id)") } }
        #expect(key.2 == key.0 && key.1 != key.0)
    }

    /// An agent needs the place in the batch and the command's name. The window leaves them out (`PeopleWordsTest`).
    @Test func aRefusalOfSeveralCommandsNamesOneForAgentsOnly() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = try await open(dir.appendingPathComponent("p.bombilla")), why = "cam keeps step with its shot, and cam is in the way"
        // b's own sound from half a second before it, and music behind it.
        try await session.apply([AddTrack(kind: .audio, id: "voice"), AddClip(track: "voice", asset: "cam", start: s(3.5), sourceStart: s(19.5), sourceDuration: s(4), id: "talk"),
                                 AddClip(track: "voice", asset: "cam", start: s(8), sourceStart: s(50), sourceDuration: s(9), id: "bed")])
        let before = await session.project, add = AddClip(track: "main", asset: "cam", start: s(4), sourceDuration: s(1), mode: .insert, id: "new")
        for who in [person, EditContext(author: Author(kind: .agent, id: "x"), follows: true)] {
            let e = await #expect(throws: EditorError.self) { try await EditContext.$current.withValue(who) { _ = try await session.apply([AddTrack(kind: .overlay, id: "more"), add]) } }
            #expect(e?.message == "command 1 (clip.add): " + why)
        }
        #expect(await session.project == before)
        try await session.close()
    }

    @Test func theAnswerSaysWhichSoundStayed() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = try await open(dir.appendingPathComponent("p.bombilla"))
        // b's own sound from half a second before it.
        try await session.apply([AddTrack(kind: .audio, id: "voice"), AddClip(track: "voice", asset: "cam", start: s(3.5), sourceStart: s(19.5), sourceDuration: s(4), id: "talk")])
        var c = RemoveClips(ids: ["a"])
        c.follow = Follow()
        for (who, cc) in [(person, [RemoveClips(ids: ["a"])]), (EditContext(author: Author(kind: .agent, id: "x")), [c])] as [(EditContext, [any EditorCommand])] {
            let r = try await EditContext.$current.withValue(EditContext(author: .person, follows: who.follows)) { try await session.apply(cc) }
            #expect(r.stayed == "cam stayed where it was, out of step with its shot: it would start before 0 s")
            #expect(try JSONValue(encoding: r)["stayed"]?.stringValue == r.stayed)
            #expect(await session.project.tracks.last?.clips[0].start == s(3.5))
            try await session.undo()
        }
        let r = try await session.apply([RemoveClips(ids: ["a"])])
        #expect(try r.stayed == nil && JSONValue(encoding: r)["stayed"] == nil)
        try await session.close()
    }
}
