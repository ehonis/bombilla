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
        // On its own original it still is a copy: before it or behind it. A
        // clip that is moved there stays as it was.
        #expect(try put(1).tracks[0].clips.map(\.id) == [id, "a", "b", "c"])
        #expect(try put(3).tracks[0].clips.map(\.id) == ["a", id, "b", "c"])
        #expect(Landing.move("a", held: ["a"], to: s(1), mouse: s(1), lane: .track("main"), .init(), ids: new, in: p).commands.isEmpty)
    }

    // MARK: where paste puts them

    /// A title at 8 s and the clip of the main track under it at 9 s.
    func titled() throws -> Project {
        var p = try base.project()
        try run(&p, RemoveClips(ids: ["x", "y", "z", "c"]))
        try run(&p, AddClip(track: "main", asset: "cam", start: s(9), sourceStart: s(40), sourceDuration: s(3), id: "c"))
        try run(&p, AddClip(track: "over", asset: "cam", start: s(8), sourceStart: s(1), sourceDuration: s(2), id: "x"))
        return p
    }

    /// Main and Over after pasting the title and its clip.
    func titles(at t: Double, into q: Project) throws -> [[String]] {
        let r = try pasted(try titled(), ["x", "c"], at: t, into: q)
        return [spans(r, "main"), spans(r, "over")]
    }

    @Test func pasteNearTheStartTakesTheNextPlaceThatWorks() throws {
        let p = try titled()
        // Before a the title would start at -1 s: behind it, and still 1 s ahead of its clip.
        for t in [0, 0.5] { #expect(try titles(at: t, into: p) == [["0.0-4.0", "4.0-7.0", "7.0-11.0", "11.0-14.0"], ["3.0-5.0", "8.0-10.0"]]) }
        // Nothing on the main track says where they go: the title is at the playhead.
        var q = p
        try run(&q, RemoveClips(ids: ["a", "b", "c", "x"]))
        #expect(try titles(at: 0, into: q) == [["1.0-4.0"], ["0.0-2.0"]])
        #expect(try titles(at: 0.5, into: q) == [["1.5-4.5"], ["0.5-2.5"]])
        #expect(try titles(at: 2, into: q) == [["3.0-6.0"], ["2.0-4.0"]])
        // The main track is too short for them: after its end.
        try run(&q, AddClip(track: "main", asset: "cam", start: s(0), sourceDuration: s(0.5), id: "short"))
        #expect(try titles(at: 0, into: q) == [["0.0-0.5", "1.0-4.0"], ["0.0-2.0"]])
    }

    @Test func clipsApartStayApart() throws {
        let p = try base.project(), q = try pasted(p, ["a", "c", "x", "z"], at: 12)
        #expect(spans(q, "main").suffix(2) == ["12.0-16.0", "20.0-24.0"] && spans(q, "over").suffix(2) == ["14.0-16.0", "22.0-24.0"])
    }

    /// Pastes `ids` again and again, each time at the end of the last ones, as ⌘V does.
    func row(_ ids: [Set<EntityID>], at t: Double, _ mode: Landing.Mode, in p: Project) throws -> (Project, [[EntityID]]) {
        var q = p, at = s(t), made: [[EntityID]] = []
        for i in ids {
            let k = copied(p, i), m = Landing.paste(k.clips, kinds: k.kinds, at: at, mode, ids: .init(), in: q)
            let new = (m.commands.last as! PasteClips).clips.map(\.clip.id)
            q = try base.apply(m.commands, to: q)
            made.append(new)
            at = q.tracks.flatMap(\.clips).filter { new.contains($0.id) }.map(\.end).max()!
        }
        return (q, made)
    }

    @Test(arguments: Landing.Mode.allCases) func pastesComeOneAfterAnother(_ mode: Landing.Mode) throws {
        let p = try base.project()
        // On the main track, a picture track and a sound track, in the middle of a clip and after the last.
        for (track, a, b) in [("main", "a", "b"), ("over", "x", "y"), ("music", "m", "m")] as [(EntityID, EntityID, EntityID)] {
            for t in [3.0, 5, 11, 40] {
                let (q, made) = try row([[a], [b], [a]], at: t, mode, in: p), on = q.tracks.first { $0.id == track }!.clips
                let i = try #require(on.firstIndex { $0.id == made[0][0] })
                #expect(on[i...].prefix(3).map(\.id) == made.flatMap { $0 }, "\(track) at \(t)")
                #expect(on[i].end == on[i + 1].start && on[i + 1].end == on[i + 2].start, "\(track) at \(t)")
                if track != "main" { #expect(on[i].start == s(t), "\(track) at \(t)") }
            }
        }
    }

    @Test func aTitleThatComesFirstLeavesTheLastPasteAlone() throws {
        // The title reaches past its clip on both sides, so two in a row cannot touch on the main track.
        var p = try titled()
        try run(&p, TrimClip(id: "x", edge: .end, by: s(3)))
        let (q, made) = try row([["x", "c"], ["x", "c"], ["x", "c"]], at: 13, .makeRoom, in: p)
        for (i, ids) in made.enumerated() {
            let title = q.tracks[1].clips.first { ids.contains($0.id) }!, under = q.tracks[0].clips.first { ids.contains($0.id) }!
            #expect(under.start - title.start == s(1), "paste \(i)")
        }
        #expect(q.tracks[1].clips[0].start == s(8))
        // Duplicate neither moves its originals.
        let d = try base.apply(Landing.duplicate(["x", "c"], .makeRoom, ids: .init(), in: p).commands, to: p)
        #expect(d.tracks[1].clips[0].start == s(8) && d.tracks[1].clips.count == 2)
    }

    @Test func aMainTrackThatWasMadeAgainIsTheOne() throws {
        let p = try base.project()
        var q = p
        try run(&q, RemoveTrack(id: "main", force: true))
        try run(&q, AddTrack(kind: .main, name: "Main 2", id: "main2"))
        try run(&q, AddClip(track: "main2", asset: "cam", start: s(0), sourceDuration: s(4), id: "n"))
        #expect(spans(try pasted(p, ["b"], at: 4, into: q), "main2") == ["0.0-4.0", "4.0-8.0"])
    }

    @Test func aLookWithOtherValuesIsNamed() throws {
        var p = try dressed()
        let was = p.looks
        #expect(Landing.changed(was, in: p).isEmpty)
        p.looks[0].exposure = -2
        #expect(Landing.changed(was, in: p) == ["Warm"])
        // Its own stays, and another name alone changes no picture.
        #expect(try pasted(p, ["x"], at: 7).looks == p.looks)
        p.looks = was
        p.looks[0].name = "Warmer"
        #expect(Landing.changed(was, in: p).isEmpty)
        p.looks = []
        #expect(Landing.changed(was, in: p).isEmpty)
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
        #expect(throws: EditorError.self) { try paste { $0.duration = .zero } }
        #expect(throws: EditorError.self) { try paste { $0.duration = s(-5) } }
        #expect(throws: EditorError.self) { try paste { ($0.sourceStart, $0.sourceDuration, $0.duration) = (.zero, s(18), s(0.01)) } }
        #expect(throws: EditorError.self) { try paste { $0.mask = Mask(); $0.mask!.width = 20 } }
        var q = p
        #expect(throws: EditorError.self) { try run(&q, PasteClips(clips: [])) }
        // A look nothing may be called, and a picked color like it.
        for l in [Look(id: "../evil", name: "E"), { var l = Look(id: "fine", name: "F"); l.picked = [PickedColor(id: "../evil", color: "#ff0000", range: 25, adjust: HSLAdjust())]; return l }()] {
            var c = p.tracks[1].clips[0]
            c.look = l.id
            #expect(throws: EditorError.self) { try run(&q, PasteClips(clips: [CopiedClip(track: "over", clip: c)], start: s(20), looks: [l])) }
        }
        #expect(q == p)
    }

    @Test func aSoundTrackTakesNoPictureSettings() throws {
        var p = try dressed()
        var c = p.tracks[1].clips[0]
        #expect(throws: EditorError.self) { try run(&p, PasteClips(clips: [CopiedClip(track: "music", clip: c)], start: s(30))) }
        // A clip that was moved there has them, and its copy pastes all the same.
        try run(&p, MoveClip(id: "x", start: s(30), track: "music"))
        #expect(p.tracks.last!.clips.last!.mask != nil)
        let k = p.copied(["x"])
        try run(&p, PasteClips(clips: k, start: s(40)))
        c = p.tracks.last!.clips.last!
        #expect(c.start == s(40) && c.gainDB == -6 && c.fadeIn == s(0.5) && c.mask == nil && c.look == nil)
    }

    @Test func whatTheAppMakesPastes() throws {
        var p = try base.project()
        try run(&p, FreezeFrame(time: s(6), duration: s(3)))
        // The fastest there is, and lengths that whole frames cut short.
        for (i, length) in [1.0, 2.4, 2.49, 4.1].enumerated() {
            let id = EntityID("fast\(i)")
            try run(&p, AddClip(track: "over", asset: "cam", start: s(30 + Double(i)), sourceStart: s(1), sourceDuration: s(length), id: id))
            try run(&p, SetClipSpeed(ids: [id], speed: 100))
            try run(&p, TrimClip(id: id, edge: .end, by: s(0.1)))
        }
        for c in p.tracks.flatMap(\.clips) {
            for fps in [24, 30, 60] {
                var q = p
                for i in q.tracks.indices { q.tracks[i].clips = [] }
                q.settings.frameRate = FrameRate(fps: fps)!
                try run(&q, PasteClips(clips: p.copied([c.id]), start: s(1)))
                #expect(q.tracks.flatMap(\.clips).count == 1, "\(c.id) at \(fps)")
            }
        }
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

    @Test func theKeyForAllTracksCutsEveryOpenOne() throws {
        var p = try base.project()
        #expect(Blade.atPlayhead(s(3), selection: ["x"], all: true, in: p).tracks == ["main", "over", "music"])
        #expect(Blade.atPlayhead(s(30), selection: [], all: true, in: p).why == "No clip is under the playhead")
        // What starts later is the rest of the film, and not the clip the playhead is in.
        #expect(Set(Blade.later(s(4), in: p)) == ["b", "c", "y", "z"] && Set(Blade.later(s(4.5), in: p)) == ["c", "z"])
        for i in p.tracks.indices where p.tracks[i].kind != .main { p.tracks[i].locked = true }
        #expect(Blade.atPlayhead(s(3), selection: [], all: true, in: p).tracks == ["main"] && Blade.later(s(4), in: p) == ["b", "c"])
        p.tracks[0].locked = true
        #expect(Blade.atPlayhead(s(3), selection: [], all: true, in: p).why == "Every track there is locked, so nothing was cut")
    }

    @Test func theKeysToAnEdgeShortenWhatIsSelected() throws {
        var p = try base.project()
        func cut(_ t: Double, _ side: DeleteToClipEdge.Side, _ selection: Set<EntityID>) throws -> Project {
            let on = Blade.toEdge(s(t), side, selection: selection, in: p)
            #expect(on.why == nil)
            return try base.apply(Blade.toEdge(s(t), side, on: on.tracks, in: p), to: p)
        }
        // A title alone: the film stays, and nothing closes up behind it.
        let title = try cut(3, .left, ["x"])
        #expect(title.tracks[0].clips == p.tracks[0].clips && title.tracks[1].clips.map(\.range) == [3, 4, 10].map { TimeRange(start: s($0), duration: s($0 == 3 ? 1 : 2)) })
        #expect(base.map(try cut(3, .right, ["x"]), "over") == ["x 2.0-3.0", "y 4.0-6.0", "z 10.0-12.0"])
        // With its shot, both are shortened, and only the film closes up.
        let both = try cut(3, .right, ["a", "x"])
        #expect(base.map(both, "main") == ["a 0.0-3.0", "b 3.0-7.0", "c 7.0-11.0"] && base.map(both, "over").first == "x 2.0-3.0")
        // The selection is somewhere else, or nothing is selected: the film.
        #expect(Blade.toEdge(s(5), .left, selection: ["x"], in: p).tracks == ["main"])
        #expect(Blade.toEdge(s(5), .left, selection: [], in: p).tracks == ["main"])
        // At a cut "left" is the clip that ends there, "right" the one that starts.
        #expect(Blade.toEdge(s(4), .left, selection: ["x"], in: p).tracks == ["over"])
        #expect(Blade.toEdge(s(4), .right, selection: ["x"], in: p).tracks == ["main"])
        #expect(Blade.toEdge(s(30), .left, selection: ["x"], in: p).why == "No clip is under the playhead")
        p.tracks[1].locked = true
        #expect(Blade.toEdge(s(3), .left, selection: ["x"], in: p).why == "Over is locked, so nothing was deleted")
    }

    @Test func theBladeCutsOneTrackOrAll() throws {
        var p = try base.project()
        #expect(Blade.cuts(s(3), on: "main", all: false, in: p) == ["main"])
        #expect(Blade.cuts(s(3), on: "main", all: true, in: p) == ["main", "over", "music"])
        p.tracks[1].locked = true
        #expect(Blade.cuts(s(3), on: "main", all: true, in: p) == ["main", "music"])
        // A cut that is there already is none, nor is a piece too thin to see.
        for t in [0.0, 4, 12, 20] { #expect(Blade.cuts(s(t), on: "main", all: true, in: p).isEmpty) }
        #expect(Blade.cuts(s(4.05), on: "main", all: false, in: p) == ["main"])
        for t in [3.95, 4.05] { #expect(Blade.cuts(s(t), on: "main", all: false, hair: s(0.1), in: p).isEmpty) }
    }
}
