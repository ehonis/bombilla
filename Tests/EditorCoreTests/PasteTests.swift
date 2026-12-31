import Foundation
import Testing
@testable import EditorCore

/// Paste, duplicate, a drag that copies, and where a cut goes.
@Suite struct PasteTests {
    let base = LandingTests()

    /// `x` with something in every field.
    func dressed() throws -> Project {
        var p = try base.project()
        p.markers = [Marker(id: "mk", time: s(2), name: "")]
        p.looks = [Look(id: "warm", name: "Warm")]
        let i = p.tracks.firstIndex { $0.id == "over" }!
        var c = p.tracks[i].clips[0]
        (c.gainDB, c.muted, c.fadeIn, c.fadeOut, c.opacity, c.look, c.anchor, c.uncovered) = (-6, true, s(0.5), s(0.25), 0.5, "warm", "mk", true)
        c.transform.scale = 1.5
        c.effects = [EffectInstance(id: "fx", effect: "blur.gaussian", kind: .filter, params: ["radius": 4])]
        c.keyframes = ["scale": [Keyframe(time: s(2.5), value: 1.2)]]
        c.mask = Mask()
        p.tracks[i].clips[0] = c
        return p
    }

    func copied(_ p: Project, _ ids: Set<EntityID>) -> (clips: [CopiedClip], kinds: [EntityID: TrackKind]) {
        (p.tracks.flatMap { t in t.clips.filter { ids.contains($0.id) }.map { CopiedClip(track: t.id, clip: $0) } },
         Dictionary(p.tracks.map { ($0.id, $0.kind) }, uniquingKeysWith: { a, _ in a }))
    }

    func pasted(_ p: Project, _ ids: Set<EntityID>, at t: Double, _ mode: Landing.Mode = .makeRoom, into q: Project? = nil) throws -> Project {
        let k = copied(p, ids), q = q ?? p
        return try base.apply(Landing.paste(k.clips, kinds: k.kinds, at: s(t), mode, looks: p.looks, ids: .init(), in: q).commands, to: q)
    }

    /// Starts and ends on a track, whatever the clips are called.
    func spans(_ p: Project, _ track: EntityID) -> [String] { p.tracks.first { $0.id == track }!.clips.map { "\($0.start.seconds)-\($0.end.seconds)" } }

    @Test func aCutClipComesBackWithEverythingOnIt() throws {
        let p = try dressed(), x = p.tracks[1].clips[0]
        var q = p
        try run(&q, RemoveClips(ids: ["x"]))
        q = try pasted(p, ["x"], at: 7, into: q)
        var back = try #require(q.tracks[1].clips.first { $0.start == s(7) })
        #expect(back.id != "x" && back.effects.map(\.id) != ["fx"])
        (back.id, back.start, back.effects[0].id) = ("x", s(2), "fx")
        #expect(back == x)
    }

    @Test func anotherVersionGetsTheLookAndLosesTheMarker() throws {
        let p = try dressed()
        var q = p
        try run(&q, AddVersion())
        try run(&q, RemoveClips(ids: ["x"]))
        try run(&q, RemoveMarkers(ids: ["mk"]))
        q.looks = []
        q = try pasted(p, ["x"], at: 0, into: q)
        let c = try #require(q.tracks[1].clips.first)
        #expect(c.look == "warm" && q.looks == p.looks && c.anchor == nil)
    }

    @Test func pasteOnMainGoesBetweenClipsAndTheTitleComesAlong() throws {
        let p = try base.project()
        // 5 s is in the first half of b: before it. x keeps its 2 s from a.
        let q = try pasted(p, ["a", "x"], at: 5)
        #expect(spans(q, "main") == ["0.0-4.0", "4.0-8.0", "8.0-12.0", "12.0-16.0"])
        #expect(q.tracks[0].clips[1].sourceStart == s(5) && q.tracks[0].clips[2].id == "b")
        #expect(spans(q, "over") == ["2.0-4.0", "4.0-6.0", "6.0-8.0", "10.0-12.0"])
    }

    @Test func overwritingMovesNothing() throws {
        let p = try base.project(), q = try pasted(p, ["a"], at: 5, .overwrite)
        #expect(spans(q, "main") == ["0.0-4.0", "4.0-5.0", "5.0-9.0", "9.0-12.0"])
        #expect(spans(q, "over") == spans(p, "over"))
    }

    @Test func aTrackThatIsGoneIsReplaced() throws {
        let p = try base.project()
        var q = p
        try run(&q, RemoveTrack(id: "over", force: true))
        let made = try pasted(p, ["x"], at: 1, into: q)
        #expect(made.tracks.count == q.tracks.count + 1 && made.tracks.contains { $0.kind == .overlay && $0.clips.map(\.start) == [s(1)] })
        try run(&q, AddTrack(kind: .overlay, name: "Titles", id: "titles"))
        #expect(spans(try pasted(p, ["x"], at: 1, into: q), "titles") == ["1.0-3.0"])
    }

    @Test func aLockedTrackSaysSo() throws {
        var p = try base.project()
        p.tracks[1].locked = true
        let k = copied(p, ["x"]), m = Landing.paste(k.clips, kinds: k.kinds, at: s(20), .makeRoom, ids: .init(), in: p)
        #expect(m.commands.isEmpty && m.why == "Over is locked")
    }

    @Test func duplicatesGoBehindTheLastOne() throws {
        let p = try base.project()
        var q = try base.apply(Landing.duplicate(["a"], .makeRoom, ids: .init(), in: p).commands, to: p)
        #expect(q.tracks[0].clips.map(\.sourceStart) == [s(5), s(5), s(15), s(25)] && spans(q, "over") == spans(p, "over"))
        q = try base.apply(Landing.duplicate(["x"], .makeRoom, ids: .init(), in: p).commands, to: p)
        #expect(spans(q, "over") == ["2.0-4.0", "4.0-6.0", "6.0-8.0", "10.0-12.0"])
    }

    @Test func aDragThatCopiesLeavesTheOriginals() throws {
        let p = try base.project(), new = Landing.IDs(), copies = Landing.copies(of: ["a"], ids: new, in: p), id = copies[0].clip.id
        func put(_ t: Double, _ lane: Landing.Lane = .track("main"), _ way: Landing.Way = .init()) throws -> Project {
            try base.apply(Landing.put(copies, lead: id, to: s(t), mouse: s(t), lane: lane, way, ids: new, in: p).commands, to: p)
        }
        #expect(try put(7).tracks[0].clips.map(\.id) == ["a", "b", id, "c"])
        // Exactly at the mouse it splits b, whose second half moves on.
        #expect(spans(try put(5, .track("main"), .init(.makeRoom, exact: true)), "main") == ["0.0-4.0", "4.0-5.0", "5.0-9.0", "9.0-12.0", "12.0-16.0"])
        #expect(try put(5, .new(.overlay)).tracks.last?.clips.map(\.id) == [id])
        #expect(base.map(try put(5, .track("over"), .init(.overwrite)), "over") == ["x 2.0-4.0", "y 4.0-5.0", "\(id) 5.0-9.0", "z 10.0-12.0"])
    }

    @Test func aClipWrittenByHandIsChecked() throws {
        let p = try base.project()
        func paste(_ change: (inout Clip) -> Void) throws {
            var c = p.tracks[1].clips[0], q = p
            change(&c)
            try run(&q, PasteClips(clips: [CopiedClip(track: "over", clip: c)], start: s(20)))
        }
        try paste { _ in }
        #expect(throws: EditorError.self) { try paste { $0.sourceStart = s(59) } }
        #expect(throws: EditorError.self) { try paste { $0.gainDB = 40 } }
        #expect(throws: EditorError.self) { try paste { $0.asset = "song" } }
        #expect(throws: EditorError.self) { try paste { $0.transform.scale = 0 } }
        #expect(throws: EditorError.self) { try paste { $0.keyframes = ["scale": []] } }
        var q = p
        #expect(throws: EditorError.self) { try run(&q, PasteClips(clips: [])) }
        #expect(q == p)
    }

    // MARK: the blade

    @Test func theKeyCutsWhatIsUnderThePlayhead() throws {
        var p = try base.project()
        #expect(Blade.atPlayhead(s(3), selection: ["x"], in: p).tracks == ["over"])
        #expect(Blade.atPlayhead(s(3), selection: ["a", "x"], in: p).tracks == ["main", "over"])
        // The selection is somewhere else: the clip under the playhead on Main.
        #expect(Blade.atPlayhead(s(5), selection: ["x"], in: p).tracks == ["main"])
        #expect(Blade.atPlayhead(s(4), selection: [], in: p).why == "The playhead is on a cut already")
        #expect(Blade.atPlayhead(s(30), selection: ["x"], in: p).why == "No clip of Main is under the playhead")
        p.tracks[0].locked = true
        #expect(Blade.atPlayhead(s(5), selection: [], in: p).why == "Main is locked, so nothing was cut")
    }

    @Test func theBladeCutsOneTrackOrAll() throws {
        var p = try base.project()
        #expect(Blade.cuts(s(3), on: "main", all: false, in: p) == ["main"])
        #expect(Blade.cuts(s(3), on: "main", all: true, in: p) == ["main", "over", "music"])
        p.tracks[1].locked = true
        #expect(Blade.cuts(s(3), on: "main", all: true, in: p) == ["main", "music"])
        let c = p.tracks[0].clips[0], f = FrameRate.fps60.frameDuration
        #expect(Blade.inside(c, s(0), .fps60) == f && Blade.inside(c, s(9), .fps60) == s(4) - f)
    }
}
