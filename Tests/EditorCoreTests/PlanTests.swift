@testable import EditorCore
import Foundation
import Testing

@Suite struct PlanTests {
    func project() -> Project {
        var p = Project(id: "p", name: "p", settings: ProjectSettings(width: 100, height: 100, frameRate: .fps30, dynamicRange: .sdr))
        p.tracks = [Track(id: "main", kind: .main, name: "Main"), Track(id: "over", kind: .overlay, name: "Over")]
        for n in ["cam", "cam2"] {
            p.media.append(MediaAsset(id: EntityID(n), path: "/\(n)", name: n, fingerprint: "", info: MediaInfo(duration: Time(seconds: 60), video: VideoInfo(width: 200, height: 100, frameRate: 30, codec: "hvc1"), audio: nil)))
        }
        return p
    }

    func run(_ p: inout Project, _ c: any EditorCommand) throws {
        var c = c
        try c.prepare(in: p)
        try c.apply(to: &p)
    }

    func clip(_ id: EntityID, _ asset: EntityID = "cam", at start: Double, from source: Double, _ length: Double) -> Clip {
        Clip(id: id, asset: asset, start: Time(seconds: start), duration: Time(seconds: length), sourceStart: Time(seconds: source), sourceDuration: Time(seconds: length))
    }

    func cards(_ p: inout Project, _ n: Int) throws {
        for i in 1...n { try run(&p, AddCard(what: "Shot \(i)", length: Time(seconds: 2), mustHave: i == 1, id: EntityID("c\(i)"))) }
    }

    @Test func fiveCardsTwoWithoutClips() throws {
        var p = project()
        try cards(&p, 5)
        #expect(p.comparePlan().missing.count == 5)
        p.tracks[0].clips = [clip("a", at: 0, from: 0, 2), clip("b", at: 2, from: 10, 3)]
        try run(&p, AttachToCard(card: "c1", clips: ["a"]))
        try run(&p, AttachToCard(card: "c2", clips: ["b"]))
        try run(&p, AttachToCard(card: "c4", media: "cam2", from: Time(seconds: 5), to: Time(seconds: 9)))
        let r = p.comparePlan()
        #expect(r.rows.map(\.state) == [.inCut, .inCut, .missing, .footage, .missing])
        #expect(r.missing.map(\.card.id) == ["c3", "c5"])
        #expect(r.rows[1].difference == Time(seconds: 1) && r.rows[1].plannedStart == Time(seconds: 2))
        #expect(r.plannedLength == Time(seconds: 10) && r.cutLength == Time(seconds: 5))
    }

    /// Footage on a card brings its clips along, however they are cut.
    @Test func clipsOfAttachedFootageBelongToTheCard() throws {
        var p = project()
        try cards(&p, 2)
        try run(&p, AttachToCard(card: "c2", media: "cam", from: Time(seconds: 10), to: Time(seconds: 20)))
        p.tracks[0].clips = [clip("a", at: 0, from: 12, 4), clip("b", at: 4, from: 30, 2), clip("d", at: 6, from: 19, 4)]
        #expect(p.cardsByClip() == ["a": "c2"])
        #expect(p.comparePlan().unplanned == ["b", "d"])
        try run(&p, SplitAt(time: Time(seconds: 1)))
        #expect(p.comparePlan().rows[1].clips.count == 2 && p.comparePlan().rows[1].length == Time(seconds: 4))
        // Attached by hand, a clip belongs elsewhere whatever it shows.
        try run(&p, AttachToCard(card: "c1", clips: ["a"]))
        #expect(p.cardsByClip()["a"] == "c1")
        try run(&p, DetachFromCard(card: "c1", clips: ["a"]))
        #expect(p.comparePlan().rows[0].state == .missing)
    }

    @Test func aSuggestionWaitsForAYes() throws {
        var p = project()
        try cards(&p, 1)
        p.tracks[0].clips = [clip("a", at: 0, from: 0, 2)]
        try run(&p, AttachToCard(card: "c1", clips: ["a"], suggest: "same place", by: "helper"))
        #expect(p.comparePlan().rows[0].state == .missing && p.plan[0].takes[0].by == "helper")
        try run(&p, AcceptSuggestion(id: p.plan[0].takes[0].id))
        #expect(p.comparePlan().rows[0].state == .inCut)
        #expect(throws: EditorError.self) { try run(&p, AcceptSuggestion(id: "c1")) }
        // A whole card nobody asked for counts for nothing until it is taken.
        try run(&p, AddCard(what: "Birds", suggest: "lovely light", id: "c9"))
        try run(&p, AttachToCard(card: "c9", media: "cam2", suggest: "lovely light"))
        #expect(p.comparePlan().rows[1].state == .suggested && p.comparePlan().missing.isEmpty)
        try run(&p, AcceptSuggestion(id: "c9"))
        #expect(p.comparePlan().rows[1].state == .footage)
    }

    @Test func onlyTheCardsThatMovedAreOutOfOrder() throws {
        var p = project()
        try cards(&p, 4)
        for (i, card) in ["c4", "c1", "c2", "c3"].enumerated() {
            var c = clip(EntityID("k\(i)"), at: Double(i * 2), from: Double(i * 5), 2)
            c.card = EntityID(card)
            p.tracks[0].clips.append(c)
        }
        let moved = p.comparePlan().rows.filter(\.moved)
        #expect(moved.map(\.card.id) == ["c4"])
        try run(&p, MoveCard(id: "c4", index: 0))
        #expect(p.comparePlan().rows.filter(\.moved).isEmpty)
        try run(&p, RemoveCards(ids: ["c4"]))
        #expect(p.tracks[0].clips[0].card == nil)
    }

    @Test func aCommentStaysOnWhatItWasPutOn() throws {
        var p = project()
        p.tracks[0].clips = [clip("a", at: 0, from: 0, 5), clip("b", "cam2", at: 5, from: 10, 5)]
        try run(&p, AddComment(text: "hold this longer", time: Time(seconds: 7), to: Time(seconds: 8), id: "n"))
        func place() -> (TimeRange, Bool) { let q = p.place(of: p.comments[0]); return (q.range, q.there) }
        #expect(place().1 && place().0 == TimeRange(start: Time(seconds: 7), end: Time(seconds: 8)))
        // Two seconds go before it, and the clip it is on is split and sped up.
        try run(&p, DeleteRange(start: Time(seconds: 1), end: Time(seconds: 3)))
        #expect(place().0.start == Time(seconds: 5))
        try run(&p, SplitAt(time: Time(seconds: 4)))
        #expect(place().0.start == Time(seconds: 5))
        let half = try #require(p.tracks[0].clips.last)
        try run(&p, SetClipSpeed(ids: [half.id], speed: 2))
        #expect(place().0.start == Time(seconds: 4.5))
        try run(&p, RemoveClips(ids: [half.id]))
        #expect(!place().1 && place().0.start == Time(seconds: 7))
        try run(&p, ReplyToComment(id: "n", text: "done", resolve: true, by: "helper"))
        #expect(p.comments[0].resolved && p.comments[0].replies == [.init(text: "done", by: "helper")])
    }

    @Test func oldProjectsOpenAndVersionsKeepTheirOwnComments() throws {
        var p = project()
        p.tracks[0].clips = [clip("a", at: 0, from: 0, 5)]
        try run(&p, AddComment(text: "x", time: .zero))
        try run(&p, AddVersion())
        try run(&p, RemoveComments(ids: [p.comments[0].id]))
        let first = try #require(p.versions.first { $0.id != p.version })
        #expect(p.comments.isEmpty && p.showing(first.id)?.comments.count == 1)
        var old = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as? [String: Any])
        old["plan"] = nil; old["comments"] = nil
        old["versions"] = (old["versions"] as? [[String: Any]])?.map { v in
            var v = v, s = v["state"] as! [String: Any]
            s["comments"] = nil
            v["state"] = s
            return v
        }
        let back = try JSONDecoder().decode(Project.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(back.plan.isEmpty && back.versions.count == 2)
    }

    @Test func aPlanTravelsAcrossCuts() throws {
        var p = project()
        try cards(&p, 2)
        let old = try JSONDecoder().decode(PlanCard.self, from: Data(#"{"id":"old","what":"Start"}"#.utf8))
        #expect(!old.shotOnDay && old.comments.isEmpty && old.reference == nil)
        p.plan.append(old)
        let before = p
        try run(&p, SetPlanTarget(length: Time(seconds: 6)))
        try run(&p, UpdateCard(id: "c1", shotOnDay: true, reference: "/frame.png"))
        try run(&p, AddComment(text: "Which lens?", card: "c1", id: "n"))
        try run(&p, ReplyToComment(id: "n", text: "Wide", resolve: true))
        try run(&p, MoveCard(id: "c1", index: 1))
        let r = p.comparePlan()
        #expect(r.target?.seconds == 6 && r.estimatedLength.seconds == 7 && r.plannedLength.seconds == 4)
        #expect(r.missing.count == 2 && p.comments.isEmpty && p.containsID("n"))
        #expect(p.differsOnlyLive(from: before) && p.tracks == before.tracks)
        try run(&p, AddVersion())
        let back = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        #expect(back == p && back.plan[1].shotOnDay && back.plan[1].comments.first?.resolved == true)
        #expect(throws: EditorError.self) { try run(&p, AddComment(text: "Again", card: "c1", time: .zero)) }
        #expect(throws: EditorError.self) { try run(&p, SetPlanTarget(length: Time(seconds: -1))) }
        try run(&p, SetPlanTarget(length: .zero))
        try run(&p, RemoveComments(ids: ["n"]))
        #expect(p.planTarget == nil && !p.containsID("n"))
    }

    @Test func onlyUnfilmedShotsAreMissingAndOnlyAcceptedShotsAreNumbered() throws {
        var p = project()
        try cards(&p, 4)
        try run(&p, AddCard(what: "Maybe", index: 1, suggest: "A cutaway"))
        p.tracks[0].clips = [clip("a", at: 0, from: 0, 3)]
        try run(&p, AttachToCard(card: "c1", clips: ["a"]))
        try run(&p, AttachToCard(card: "c2", media: "cam2"))
        try run(&p, UpdateCard(id: "c3", shotOnDay: true))
        let r = p.comparePlan()
        #expect(r.rows.map(\.state) == [.inCut, .suggested, .footage, .filmed, .missing])
        #expect(r.rows.map(\.number) == [1, nil, 2, 3, 4])
        #expect(r.missing.map(\.card.id) == ["c4"])
        #expect(throws: EditorError.self) { try run(&p, UpdateCard(id: "c4", reference: "/film.mov")) }
    }

    @Test func detachAfterRemarkingClearsOnlyUncoveredClipsOfThatFileInEveryVersion() throws {
        var p = project()
        try cards(&p, 1)
        p.tracks[0].clips = [clip("a", at: 0, from: 0, 3)]
        try run(&p, AttachToCard(card: "c1", clips: ["a"]))
        let id = p.plan[0].takes[0].id
        try run(&p, AddVersion())
        try run(&p, AttachToCard(card: "c1", take: id, from: Time(seconds: 6), to: Time(seconds: 9)))
        var other = p
        try run(&p, DetachFromCard(card: "c1", takes: [id]))
        for v in p.versions {
            let cut = try #require(p.showing(v.id))
            #expect(cut.tracks[0].clips[0].card == nil && cut.comparePlan().rows[0].toShoot)
        }
        try run(&other, AttachToCard(card: "c1", media: "cam", to: Time(seconds: 4)))
        other.tracks[0].clips.append(clip("b", "cam2", at: 3, from: 6, 3))
        other.tracks[0].clips[1].card = "c1"
        try run(&other, DetachFromCard(card: "c1", takes: [id]))
        #expect(other.tracks[0].clips.map(\.card) == ["c1", "c1"])
    }

    @Test func markingATakeKeepsItsIdentityAndTheCut() throws {
        var p = project()
        try cards(&p, 1)
        p.tracks[0].clips = [clip("a", at: 0, from: 0, 5)]
        try run(&p, AttachToCard(card: "c1", clips: ["a"]))
        let before = p.tracks, t = p.plan[0].takes[0]
        try run(&p, AttachToCard(card: "c1", take: t.id, from: Time(seconds: 1), to: Time(seconds: 4)))
        #expect(p.tracks == before && p.plan[0].takes == [.init(id: t.id, asset: t.asset, from: Time(seconds: 1), to: Time(seconds: 4))])
        #expect(throws: EditorError.self) { try run(&p, AttachToCard(card: "c1", take: t.id, to: .zero)) }
    }

    @Test func writingThePlanMakesNoNewPicture() throws {
        var p = project()
        p.tracks[0].clips = [clip("a", at: 0, from: 0, 5)]
        let before = p
        try cards(&p, 1)
        try run(&p, AttachToCard(card: "c1", clips: ["a"]))
        try run(&p, AddComment(text: "x", time: .zero))
        #expect(p.differsOnlyLive(from: before))
        #expect(ProjectDiff(from: before, to: p) == ProjectDiff(from: before, to: before))
    }
}
