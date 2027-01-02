import Foundation
import Testing
@testable import EditorCore

/// Where a hand puts things exactly, and the sound of a shot, which keeps step
/// with it or is left where it was.
@Suite struct StepTests {
    let f = FollowTests(), g = GestureTests()

    func start(_ p: Project, _ id: EntityID) -> Double { g.start(p, id) }

    // MARK: ⌥ with the title in the hand

    /// The same clips held: by the shot or by its title, on the title's lane or on a new one.
    @Test func whicheverClipTheMouseHoldsTheFilmIsTheSame() throws {
        let p = try f.project()
        func put(_ id: EntityID, _ held: Set<EntityID>, by: Double, _ lane: Landing.Lane, follows: Bool = true) throws -> Project {
            let at = s(start(p, id) + by), ids = Landing.IDs()
            let m = Landing.move(id, held: held, to: at, mouse: at, lane: lane, .init(exact: true, follows: follows), ids: ids, in: p)
            #expect(m.why == nil && !m.commands.isEmpty)
            guard !follows else { return try g.hand(p, m.commands) }
            var q = p
            for var c in m.commands { try c.prepare(in: q); try c.apply(to: &q) }
            return q
        }
        let byShot = try put("b", ["b", "t2"], by: 4.5, .track("main"))
        #expect(byShot.tracks[0].end == s(12) && [start(byShot, "a"), start(byShot, "b"), start(byShot, "t2")] == [0, 4.5, 5.5])
        let byTitle = try put("t2", ["b", "t2"], by: 4.5, .track("over"))
        #expect(f.starts(byTitle, "over") == f.starts(byShot, "over") && f.marks(byTitle) == f.marks(byShot))
        #expect(byTitle.tracks[0].clips.map(\.range) == byShot.tracks[0].clips.map(\.range))
        // On a lane of its own the title is elsewhere, and the film as before.
        let above = try put("t2", ["b", "t2"], by: 4.5, .new(.overlay))
        #expect(above.tracks.first { $0.kind == .main }!.clips.map(\.range) == byShot.tracks[0].clips.map(\.range))
        #expect(above.tracks.last { $0.kind == .overlay }!.clips.map(\.start) == [s(5.5)] && start(above, "t3") == start(byShot, "t3"))
        // With the switch off nothing follows, and there is no black either.
        #expect(try put("t2", ["b", "t2"], by: 4.5, .track("over"), follows: false).tracks[0].clips.map(\.range) == byShot.tracks[0].clips.map(\.range))
        // Two shots that lay apart: picked up by the title as by the shot under it.
        for (title, shot, held) in [("t3", "c", ["a", "c", "t3"]), ("t1", "a", ["a", "c", "t1"])] as [(EntityID, EntityID, Set<EntityID>)] {
            let (x, y) = (try put(title, held, by: 2.5, .track("over")), try put(shot, held, by: 2.5, .track("main")))
            #expect(x.tracks[0].clips.map(\.range) == y.tracks[0].clips.map(\.range) && f.starts(x, "over") == f.starts(y, "over"), "\(title)")
            #expect(zip(x.tracks[0].clips, x.tracks[0].clips.dropFirst()).allSatisfy { $0.end == $1.start } && x.tracks[0].end == s(12))
        }
        // A copy leaves the shot where it is, and Overwrite the hole, whoever asks.
        let ids = Landing.IDs(), copies = Landing.copies(of: ["b", "t2"], ids: ids, in: p)
        let m = Landing.put(copies, lead: copies.first { $0.track == "over" }!.clip.id, to: s(9.5), mouse: s(9.5), lane: .track("over"), .init(exact: true, follows: true), ids: ids, in: p)
        #expect(try g.hand(p, m.commands).tracks[0].end == s(16))
    }

    /// An exact copy, held by each of its clips in turn and brought as far: the same film, as long as before plus the copies.
    @Test(arguments: [true, false])
    func whicheverClipTheMouseHoldsACopyIsTheSame(_ follows: Bool) throws {
        let p = try f.project(), names = ["a", "b", "c"]
        func copy(_ id: EntityID, _ held: Set<EntityID>, by: Double, _ lane: Landing.Lane) throws -> Project {
            var ids = Landing.IDs()
            ids.seed = "copy"
            let clips = Landing.copies(of: held, ids: ids, in: p), at = s(start(p, id) + by)
            let lead = try #require(zip(p.copied(held), clips).first { $0.0.clip.id == id }?.1.clip.id)
            let m = Landing.put(clips, lead: lead, to: at, mouse: at, lane: lane, .init(exact: true, follows: follows), ids: ids, in: p)
            #expect(m.why == nil && !m.commands.isEmpty && m.closesUp == (held.count { names.contains($0.raw) } > 1))
            guard !follows else { return try g.hand(p, m.commands) }
            var q = p
            for var c in m.commands { try c.prepare(in: q); try c.apply(to: &q) }
            return q
        }
        func film(_ q: Project) -> [Clip] { q.tracks.first { $0.kind == .main }!.clips }
        // One shot with its title and its cue: by each of the three. Then shots that lie
        // apart, by a title and by the shot it is on, which is the one a move goes by too.
        for (shot, others, held, by) in [("b", ["t2", "hit"], ["b", "t2", "hit"], 5.5), ("c", ["t3"], ["a", "c", "t3"], 2.5), ("a", ["t1"], ["a", "c", "t1"], 2.5), ("a", ["t1"], ["a", "c", "t1", "t3"], 9)] as [(EntityID, [EntityID], Set<EntityID>, Double)] {
            let right = try copy(shot, held, by: by, .track("main")), long = held.reduce(12.0) { $0 + (names.contains($1.raw) ? 4 : 0) }
            #expect(film(right).last?.end == s(long))
            for id in others {
                let own = p.tracks[try p.locate(clip: id).track], kind = own.kind
                for lane in [Landing.Lane.track(own.id), .new(kind)] {
                    let q = try copy(id, held, by: by, lane), what = "\(held.sorted()) by \(id), \(lane)"
                    #expect(film(q).map(\.range) == film(right).map(\.range), "\(what)")
                    #expect(film(q)[0].start == .zero && zip(film(q), film(q).dropFirst()).allSatisfy { $0.end == $1.start }, "\(what): black")
                    if lane == .track(own.id) { #expect(q.tracks.map { $0.clips.map(\.range) } == right.tracks.map { $0.clips.map(\.range) }, "\(what)") }
                    // Only the film is cut: every title and cue there was is whole.
                    for c in p.tracks.filter({ $0.kind != .main }).flatMap(\.clips) { #expect(q.tracks.flatMap(\.clips).first { $0.id == c.id }?.duration == c.duration, "\(what): \(c.id)") }
                    #expect(q.tracks.filter { $0.kind != .main }.flatMap(\.clips).count == p.tracks.filter { $0.kind != .main }.flatMap(\.clips).count + held.count { !names.contains($0.raw) }, "\(what)")
                }
            }
        }
    }

    // MARK: ⌥ with a sound alone

    /// Cues at 2.25 and 5.5, music from 6.5 to 9.5 on their lane.
    private func lane() throws -> Project {
        var p = try f.project()
        try run(&p, RemoveClips(ids: ["tap"]))
        try run(&p, AddClip(track: "fx", asset: "song", start: s(6.5), sourceDuration: s(3), id: "swell"))
        try run(&p, AddClip(track: "fx", asset: "song", start: s(2.25), sourceDuration: s(0.5), id: "early"))
        return p
    }

    @Test(arguments: ["move", "copy", "file"])
    func aSoundPutInExactlyLeavesTheMusic(_ how: String) throws {
        let p = try lane(), ids = Landing.IDs(), way = Landing.Way(exact: true, follows: true)
        func put(_ t: Double, _ way: Landing.Way = way) throws -> Landing.Move {
            switch how {
            case "move": return Landing.move("hit", held: ["hit"], to: s(t), mouse: s(t), lane: .track("fx"), way, ids: ids, in: p)
            case "copy":
                let c = Landing.copies(of: ["hit"], ids: ids, in: p)
                return Landing.put(c, lead: c[0].clip.id, to: s(t), mouse: s(t), lane: .track("fx"), way, ids: ids, in: p)
            default: return Landing.add([.init(try p.asset("song"), clip: "new", range: TimeRange(start: .zero, duration: s(0.5)))], at: s(t), mouse: s(t), way, ids: ids, in: p) { _ in .track("fx") }
            }
        }
        // Free: in it goes, and nothing else moves.
        var q = try g.hand(p, put(3.5).commands)
        #expect([start(q, "early"), start(q, "swell")] == [2.25, 6.5] && q.tracks[2].clips.contains { $0.start == s(3.5) && $0.duration == s(0.5) })
        // Into a cue, which is cut there as ever.
        q = try g.hand(p, put(2.5).commands)
        #expect(q.tracks[2].clips.map(\.start).prefix(3) == [s(2.25), s(2.5), s(3)] && start(q, "swell") == 6.5)
        #expect(q.tracks[2].clips.filter { $0.id == "swell" }.map(\.duration) == [s(3)])
        // On the music: no, and why.
        for t in [7.0, 6.25] {
            let m = try put(t)
            #expect(m.commands.isEmpty && m.why == "song stays where it is, and is in the way")
        }
        // Overwrite is meant to cover it, and with the switch off all moves on as before.
        #expect(start(try g.hand(p, put(7, .init(.overwrite, follows: true)).commands), "swell") == 6.5)
        q = p
        for var c in try put(3.5, .init(exact: true)).commands { try c.prepare(in: q); try c.apply(to: &q) }
        #expect(start(q, "swell") == 7)
    }

    @Test func aRefusedFileMakesNoTrack() throws {
        let p = try lane()
        let picture = Landing.Item(try p.asset("cam"), clip: "pic", range: TimeRange(start: .zero, duration: s(1)))
        let sound = Landing.Item(try p.asset("song"), clip: "new", range: TimeRange(start: .zero, duration: s(0.5)))
        let m = Landing.add([picture, sound], at: s(7), mouse: s(7), .init(exact: true, follows: true), ids: .init(), in: p) { $0 ? .track("fx") : .new(.overlay) }
        #expect(m.commands.isEmpty && m.why != nil)
    }

    // MARK: speed

    @Test func aShotThatIsFasterAndAsLongAsBeforeTakesItsTitlesAlong() throws {
        let p = try f.project()
        let q = try g.hand(p, [SetClipSpeed(ids: ["b"], speed: 2), TrimClip(id: "b", edge: .end, by: s(2), mode: .ripple)])
        #expect(q.tracks[0].clips.map(\.range) == p.tracks[0].clips.map(\.range))
        #expect([start(q, "t2"), start(q, "hit")] == [4.5, 4.75] && f.marks(q) == ["say 5.0", "lands 9.5"])
    }

    // MARK: the sound of a shot

    /// Main: a, b, c of 4 s, then 80 s of pictures with a cut at 76. A voice of
    /// 65 s from 3.5 runs in step with b only; music from 70 to 82 on its lane.
    private func interview(music: Bool = true) throws -> Project {
        var p = try f.project()
        p.media[0].info.duration = s(200)
        try run(&p, AddTrack(kind: .audio, id: "voice"))
        try run(&p, AddClip(track: "voice", asset: "cam", start: s(3.5), sourceStart: s(14.5), sourceDuration: s(65), id: "talk"))
        if music { try run(&p, AddClip(track: "voice", asset: "song", start: s(70), sourceDuration: s(12), id: "swell")) }
        try run(&p, AddClip(track: "main", asset: "cam", start: s(12), sourceStart: s(90), sourceDuration: s(80), id: "pictures"))
        try run(&p, SplitAt(time: s(76), tracks: ["main"]))
        return p
    }

    @Test func aVoiceKeepsStepOrTheShotStays() throws {
        let p = try interview(), why = "cam keeps step with its shot, and song is in the way"
        #expect(start(try g.hand(try interview(music: false), [ReorderClips(ids: ["b"], before: "pictures")]), "talk") == 7.5)
        // Every way to put it somewhere.
        let way = Landing.Way(pull: s(0.2), follows: true), ids = Landing.IDs()
        let landings: [[any EditorCommand]] = [
            [ReorderClips(ids: ["b"], before: "pictures")],
            Landing.move("b", held: ["b"], to: s(8), mouse: s(11), lane: .track("main"), way, ids: ids, in: p).commands,
            Landing.move("b", held: ["b"], to: s(12), mouse: s(12), lane: .track("main"), .init(exact: true, follows: true), ids: ids, in: p).commands,
            Landing.paste(p.copied(["a"]), kinds: [:], at: s(4), .makeRoom, follows: true, ids: ids, in: p).commands,
        ]
        for c in landings {
            #expect(!c.isEmpty)
            #expect(c.following(in: p).follows.refusal == why)
            // Where there is little room the names give way, never the reason.
            #expect(c.following(in: p).follows.refusal(names: 3) == "cam keeps step with its shot, and so… is in the way")
            var q = p
            let e = #expect(throws: EditorError.self) { for var c in c.following(in: p) { try c.prepare(in: q); try c.apply(to: &q) } }
            #expect(e?.message == why)
        }
        // An agent that asks for follow hears the same, and what to do about it.
        var c = ReorderClips(ids: ["b"], before: "pictures")
        c.follow = Follow()
        let e = #expect(throws: EditorError.self) { try c.prepare(in: p) }
        #expect(e?.message.contains(why) == true && e?.message.contains("Move clip swell first, or leave out follow") == true)
        c.follow = nil
        try c.prepare(in: p)
    }

    /// h is put where the voice of b was, which pushes that voice on to where the one of c would go.
    @Test func aVoiceThatGoesBackNamesWhatWasInItsWay() throws {
        var p = try f.project()
        p.media[0].info.duration = s(200)
        try run(&p, AddTrack(kind: .audio, id: "voice"))
        for (id, asset, at, from, length) in [("h", "song", 0, 0, 1), ("v1", "cam", 3.5, 14.5, 2), ("v2", "cam", 9.5, 26.5, 2)] as [(EntityID, EntityID, Double, Double, Double)] {
            try run(&p, AddClip(track: "voice", asset: asset, start: s(at), sourceStart: s(from), sourceDuration: s(length), id: id))
        }
        let all = [MoveClip(id: "a", start: s(8), mode: .push, along: ["h"], starts: [s(3.5)], ripple: true)].following(in: p).follows
        #expect(all.apart.map { $0.past?.id } == ["h", "v1"] && all.apart.allSatisfy { $0.why == "\($0.past!.name) is in the way" })
    }

    @Test func aLongNameIsCutAndTheReasonStays() throws {
        var p = try interview()
        for i in p.media.indices { p.media[i].name = "A very long name of a recording \(i).mov" }
        let f = [TrimClip(id: "a", edge: .end, by: s(2), mode: .ripple)].following(in: p).follows
        #expect(f.stayed?.contains("A very long name of a recording 1 is in the way") == true)
        #expect(f.stayed(names: 8) == "A very … stayed where it was, out of step with its shot: A very … is in the way")
    }

    @Test func anotherEditGoesAheadAndSaysThatTheVoiceStayed() throws {
        let p = try interview()
        func edit(_ c: some EditorCommand) throws -> (at: Double, says: String?) {
            let all = [c as any EditorCommand], q = try g.hand(p, all)
            #expect(start(q, "swell") == 70)
            return (start(q, "talk"), all.following(in: p).follows.stayed)
        }
        // With b a second later the voice would end in the music.
        var r = try edit(TrimClip(id: "a", edge: .end, by: s(2), mode: .ripple))
        #expect(r.at == 3.5 && r.says == "cam stayed where it was, out of step with its shot: song is in the way")
        // With a gone it would start before the film does.
        r = try edit(RemoveClips(ids: ["a"]))
        #expect(r.at == 3.5 && r.says == "cam stayed where it was, out of step with its shot: it would start before 0 s")
        // Ordinary music says nothing, and neither does a voice that goes along.
        r = try edit(TrimClip(id: "a", edge: .end, by: s(-1), mode: .ripple))
        #expect(r.at == 2.5 && r.says == nil)
        let plain = try f.project()
        for c in [RemoveClips(ids: ["a"]), DeleteRange(start: s(1), end: s(2))] as [any EditorCommand] { #expect([c].following(in: plain).follows.stayed == nil) }
    }

    /// Two voices of two shots on one lane, each from half a second before its picture.
    @Test func voicesNeverPushOneAnotherOn() throws {
        var p = try f.project()
        try run(&p, AddTrack(kind: .audio, id: "voice"))
        try run(&p, AddClip(track: "voice", asset: "cam", start: s(3.5), sourceStart: s(14.5), sourceDuration: s(4), id: "vb"))
        try run(&p, AddClip(track: "voice", asset: "cam", start: s(7.5), sourceStart: s(24.5), sourceDuration: s(4), id: "vc"))
        let q = try g.hand(p, [AddClip(track: "main", asset: "cam", start: s(4), sourceDuration: s(1), mode: .insert, id: "new")])
        #expect([start(q, "vb"), start(q, "vc")] == [4.5, 8.5])
        // A cue that lands on that lane goes beside them.
        let m = Landing.add([.init(try p.asset("song"), clip: "cue", range: TimeRange(start: .zero, duration: s(0.5)))], at: s(4), mouse: s(4), .init(pull: s(0.2), follows: true), ids: .init(), in: p) { _ in .track("voice") }
        let r = try g.hand(p, m.commands)
        #expect([start(r, "cue"), start(r, "vb"), start(r, "vc")] == [3, 3.5, 7.5])
    }

    // MARK: no cut to go to

    /// A shot and a cue six seconds before it, which stays as the music does: at 0 and at 4 s it would
    /// start before the film, and at each later cut it comes down on something that stays.
    private func far() throws -> Project {
        var p = makeProject()
        for (id, kind) in [("over", .overlay), ("fx", .audio), ("voice", .audio)] as [(EntityID, TrackKind)] { try run(&p, AddTrack(kind: kind, id: id)) }
        for (id, at, from, length) in [("a", 0, 5, 4), ("b", 4, 15, 6), ("c", 10, 30, 1)] as [(EntityID, Double, Double, Double)] {
            try run(&p, AddClip(track: "main", asset: "cam", start: s(at), sourceStart: s(from), sourceDuration: s(length), id: id))
        }
        try run(&p, AddClip(track: "over", asset: "cam", start: s(9), sourceDuration: s(1), id: "still"))
        for (track, id, at, length) in [("music", "bed", 0, 11), ("fx", "cue", 4, 3), ("fx", "after", 7, 2), ("voice", "talk", 3, 6)] as [(EntityID, EntityID, Double, Double)] {
            try run(&p, AddClip(track: track, asset: "song", start: s(at), sourceDuration: s(length), id: id))
        }
        try run(&p, AddMarker(time: s(1), name: "m", id: "m"))
        try run(&p, SetClipAnchor(ids: ["bed", "cue", "after"], marker: "m"))
        return p
    }

    /// Set down as near as it goes, the shot would be off the cut, with black before it.
    @Test func withNoCutLeftNothingLands() throws {
        let p = try far(), way = Landing.Way(pull: s(0.3), follows: true)
        #expect(Set(["bed", "cue", "after", "talk"]).isSubset(of: p.staying(besides: []).clips))
        func refused(_ m: Landing.Move, _ why: String, _ at: SourceLocation = #_sourceLocation) { #expect(m.commands.isEmpty && m.why == why, sourceLocation: at) }
        // Moved by the sound, to a lane with a voice under the later cut, and by a picture that comes to the film.
        refused(Landing.move("cue", held: ["c", "cue"], to: s(0), mouse: s(0), lane: .track("voice"), way, ids: .init(), in: p), "song would start before 0 s")
        refused(Landing.move("still", held: ["still", "cue"], to: s(5), mouse: s(5.5), lane: .track("main"), way, ids: .init(), in: p), "song would start before 0 s")
        // Copied by each of the two. The sound itself is in the way of its copy, and is named where the mouse points at a later cut.
        for (lane, to, mouse, why) in [("fx", 0, 0, "song would start before 0 s"), ("main", 6, 6.5, "song would start before 0 s"), ("fx", 4, 4, "song stays where it is, and is in the way")] as [(EntityID, Double, Double, String)] {
            let ids = Landing.IDs(), copies = Landing.copies(of: ["c", "cue"], ids: ids, in: p)
            let lead = try #require(copies.first { $0.track == lane }).clip.id
            refused(Landing.put(copies, lead: lead, to: s(to), mouse: s(mouse), lane: .track(lane), way, ids: ids, in: p), why)
        }
    }

    @Test func anAgentIsToldThatNoCutIsLeft() throws {
        let p = try far()
        var m = MoveClip(id: "cue", start: s(0), track: "voice", mode: .push, along: ["c"], ripple: true)
        var q = p
        try run(&q, m)
        // Without `follow` all else makes room, as it always did.
        let film = try #require(q.tracks.first { $0.kind == .main }).clips
        #expect(film[0].start == .zero && zip(film, film.dropFirst()).allSatisfy { $0.end == $1.start } && q.tracks.first { $0.id == "voice" }?.clips.contains { $0.id == "cue" } == true)
        m.follow = Follow()
        let e = #expect(throws: EditorError.self) { try m.prepare(in: p) }
        #expect(e?.parameter == "along" && e?.message.contains("no place on the main track") == true)
    }

    // MARK: what is said

    @Test func aPasteThatGoesElsewhereSaysWhy() throws {
        // Two shots and a cue, music under the rest.
        var p = try g.long()
        try run(&p, AddClip(track: "fx", asset: "song", start: s(0.2), sourceDuration: s(0.4), id: "cue"))
        try run(&p, AddClip(track: "fx", asset: "song", start: s(1), sourceDuration: s(29), id: "bed"))
        func paste(_ ids: Set<EntityID>, _ t: Double) throws -> (Double, String?) {
            let m = Landing.paste(p.copied(ids), kinds: [:], at: s(t), .makeRoom, follows: true, ids: .init(), in: p), q = try g.hand(p, m.commands)
            return (q.tracks.flatMap(\.clips).filter { $0.id.raw.hasPrefix("clip_") }.map(\.start.seconds).min()!, m.aside)
        }
        #expect(try paste(["s0", "cue"], 9) == (30, "song is in the way"))
        #expect(try paste(["cue"], 9) == (30, "song is in the way"))
        #expect(try paste(["cue"], 0.6) == (0.6, nil))
        // Between two shots is where a shot goes: nothing to say.
        #expect(try paste(["s0"], 9) == (9, nil) && paste(["s0"], 9.25) == (9, nil))
        let m = Landing.duplicate(["s0", "cue"], .makeRoom, follows: true, ids: .init(), in: p)
        #expect(m.aside == "song is in the way")
    }

    @Test func onlyWhatIsSomewhereElseIsCounted() throws {
        var p = try g.long()
        try run(&p, AddClip(track: "fx", asset: "song", start: s(0.2), sourceDuration: s(0.4), id: "cue"))
        try run(&p, AddClip(track: "fx", asset: "song", start: s(1), sourceDuration: s(29), id: "bed"))
        let m = Landing.add([.init(try p.asset("song"), clip: "new", range: TimeRange(start: .zero, duration: s(0.5)))], at: s(9), mouse: s(9), .init(pull: s(0.2), follows: true), ids: .init(), in: p) { _ in .track("fx") }
        let f = m.commands.following(in: p).follows, q = try g.hand(p, m.commands)
        // The command pushed both on, and the bed is back: the journal says both, the label one.
        let elsewhere = ["cue", "bed"].filter { start(q, EntityID($0)) != start(p, EntityID($0)) }
        #expect(start(q, "bed") == 1 && f.clips.count > elsewhere.count)
        #expect(f.words == (elsewhere.isEmpty ? "" : "\(elsewhere.count) clip follows"))
    }
}
