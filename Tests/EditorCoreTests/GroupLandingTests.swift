import Foundation
import Testing
@testable import EditorCore

extension LandingTests {
    @Test func collisionMovesBothTracksToTheNearestCommonGap() throws {
        let p = try gapped()
        let q = try moved(p, "u", ["u", "tap"], to: 12.5, mouse: 12.6, "over").project
        #expect(map(q, "over") == ["t 12.0-15.0", "u 15.0-16.0"])
        #expect(map(q, "music") == ["bed 0.0-10.0", "tap 11.0-11.5"])
        let copies = Landing.copies(of: ["u", "tap"], ids: .init(), in: p)
        let lead = try #require(copies.first { $0.track == "over" })
        let move = Landing.put(copies, lead: lead.clip.id, to: s(12.5), mouse: s(12.6), lane: .track("over"), .init(), ids: .init(), in: p)
        let placed = try apply(move.commands, to: p)
        #expect(placed.tracks[1].clips.map(\.start) == [s(12), s(15), s(20)])
        #expect(placed.tracks[2].clips.map(\.start) == [s(0), s(11), s(16)])
    }

    @Test func preparedGroupRecordsItsLandingForReplay() throws {
        let p = try gapped()
        var command = MoveClip(id: "u", start: s(11), mode: .push, along: ["tap"])
        try command.prepare(in: p)
        #expect(command.start == s(15))
        #expect(command.starts == [s(11)])
        var q = p, replay = p
        try command.apply(to: &q)
        let saved = try JSONEncoder().encode(command)
        try JSONDecoder().decode(MoveClip.self, from: saved).apply(to: &replay)
        #expect(q == replay)
        #expect(map(q, "music") == ["bed 0.0-10.0", "tap 11.0-11.5"])
    }

    @Test func exactGroupInsertKeepsTheOtherTracksInSync() throws {
        let p = try gapped()
        let q = try moved(p, "u", ["u", "tap"], to: 11, "over", .init(exact: true)).project
        #expect(q.tracks[1].clips.first?.start == s(11))
        #expect(q.tracks[2].clips.first(where: { $0.id == "tap" })?.start == s(7))
    }

    @Test func librarySplitsAtThePlayheadAndMovesTheTail() throws {
        let p = try short(project(), 3)
        let q = try apply(Landing.addAtPlayhead([.init(try p.asset("short"), clip: "new")], s(5), .makeRoom, ids: .init(), in: p), to: p)
        let clips = q.tracks[0].clips
        #expect(clips.map(\.start) == [s(0), s(4), s(5), s(8), s(11)])
        #expect(clips[2].id == "new" && clips[3].sourceStart == s(16))
    }
}
