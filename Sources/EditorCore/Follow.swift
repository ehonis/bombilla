/// Titles, sounds and markers that go with their shot. When an edit moves a
/// shot of the main track, a clip on another track moves by what the moment of
/// footage under its start moved, and so does a marker.
///
/// As an argument it is true or false. `prepare` works the new starts out and
/// stores them here, so replaying a journal never decides anything again: one
/// from before this has no starts, and nothing follows.
public struct Follow: Codable, Equatable, Sendable {
    public var on: Bool
    /// The new start of each clip that goes along, and the new time of each marker, by id.
    public var clips: [String: Time] = [:], markers: [String: Time] = [:]

    public init(_ on: Bool = true) { self.on = on }

    public var isEmpty: Bool { clips.isEmpty && markers.isEmpty }

    /// "3 clips follow"
    public var words: String {
        func say(_ n: Int, _ what: String) -> String { n == 1 ? "1 \(what) follows" : "\(n) \(what)s follow" }
        return !clips.isEmpty ? say(clips.count, "clip") : !markers.isEmpty ? say(markers.count, "marker") : ""
    }

    private enum CodingKeys: String, CodingKey { case clips, markers }

    public init(from decoder: Decoder) throws {
        if let on = try? decoder.singleValueContainer().decode(Bool.self) { self.init(on); return }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        clips = try c.decodeIfPresent([String: Time].self, forKey: .clips) ?? [:]
        markers = try c.decodeIfPresent([String: Time].self, forKey: .markers) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        if isEmpty {
            var c = encoder.singleValueContainer()
            return try c.encode(on)
        }
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(clips, forKey: .clips)
        try c.encode(markers, forKey: .markers)
    }
}

/// A command that can move shots of the main track, and what lies on them with it.
public protocol FollowsShots: EditorCommand {
    var follow: Follow? { get set }
    /// The change itself, without what follows it.
    func edit(_ p: inout Project) throws
    /// Clips it moves or brings itself. They go where it says, and never twice.
    var own: Set<EntityID> { get }
    /// Tracks besides the main one on which it moves all clips itself.
    func tracksItMoves(in p: Project) -> Set<EntityID>
    /// It pushes clips on other tracks aside too, so those are placed again from where they were.
    var pushes: Bool { get }
}

extension FollowsShots {
    public static var followParameter: Parameter {
        Parameter("follow", .boolean, "When this moves a shot of the main track, the titles, sounds and markers over it go with it: each by what the moment under its start moved. Music stays: a sound under more than one shot, or longer than its own. So do locked tracks, and what lay on a part that is gone. Default false. The answer lists the new starts")
    }

    public var own: Set<EntityID> { [] }
    public func tracksItMoves(in p: Project) -> Set<EntityID> { [] }
    public var pushes: Bool { false }

    public mutating func prepare(in p: Project) throws { takeAlong(in: p) }

    public func apply(to p: inout Project) throws {
        try edit(&p)
        follow?.put(on: &p)
    }

    /// The last step of `prepare`: where everything that follows will be. What
    /// stops the edit is said when it is applied.
    mutating func takeAlong(in p: Project) {
        guard follow?.on == true else { return }
        follow = Follow()
        var q = p
        guard (try? edit(&q)) != nil else { return }
        follow = Follow.starts(from: p, to: q, own: own, moved: tracksItMoves(in: p), pushed: pushes)
    }
}

extension [any EditorCommand] {
    /// The same commands, with what lies on the shots they move going along.
    public func following(_ on: Bool = true) -> Self {
        guard on else { return self }
        return map { c in
            guard var f = c as? any FollowsShots, f.follow == nil else { return c }
            f.follow = Follow()
            return f
        }
    }

    /// Everything that goes along in them.
    public var follows: Follow {
        reduce(into: Follow()) { all, c in
            guard let f = (c as? any FollowsShots)?.follow else { return }
            all.clips.merge(f.clips) { $1 }
            all.markers.merge(f.markers) { $1 }
        }
    }
}

extension Follow {
    func put(on p: inout Project) {
        guard !isEmpty else { return }
        for t in p.tracks.indices where p.tracks[t].clips.contains(where: { clips[$0.id.raw] != nil }) {
            for c in p.tracks[t].clips.indices { if let at = clips[p.tracks[t].clips[c].id.raw] { p.tracks[t].clips[c].start = at } }
            p.tracks[t].clips.sort { $0.start < $1.start }
        }
        guard !markers.isEmpty else { return }
        for i in p.markers.indices { if let at = markers[p.markers[i].id.raw] { p.markers[i].time = at } }
        p.markers.sort { ($0.time, $0.id.raw) < ($1.time, $1.id.raw) }
    }

    static func starts(from old: Project, to new: Project, own: Set<EntityID>, moved: Set<EntityID>, pushed: Bool) -> Follow {
        var out = Follow()
        guard let shots = Shots(old, new, own: own) else { return out }
        let film = shots.film, was = Dictionary(old.tracks.flatMap { $0.clips }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        /// Music, and a frame or a logo over the whole film: neither goes with one shot of it.
        func lasts(_ c: Clip, on t: Track) -> Bool {
            let c = was[c.id] ?? c
            guard t.kind == .audio else { return film.clips.count > 1 && c.start <= film.clips[0].start && c.end >= film.end }
            let under = film.overlapping(c.range)
            return under.count > 1 || under.first.map { c.duration > $0.duration } == true
        }

        // A marker takes along what is anchored to it. What can't go holds it.
        var anchored: [EntityID: Bool] = [:]
        for t in new.tracks where t.id != film.id && !moved.contains(t.id) {
            for c in t.clips { if let m = c.anchor, !own.contains(c.id) { anchored[m] = anchored[m] == true || t.locked || lasts(c, on: t) } }
        }
        var by: [EntityID: Time] = [:]
        for m in old.markers where anchored[m.id] != true {
            guard let shift = shots.shift(at: m.time)?.by, shift != .zero, m.time + shift >= .zero else { continue }
            by[m.id] = shift
            out.markers[m.id.raw] = m.time + shift
        }

        let known = Set(new.markers.map(\.id))
        for t in new.tracks where t.id != film.id && !t.locked && !moved.contains(t.id) {
            var full = t, loose: [(clip: Clip, was: Time)] = [], any = false
            full.clips = []
            for c in t.clips {
                if own.contains(c.id) || lasts(c, on: t) { full.clips.append(c); continue }
                let from = was[c.id]?.start ?? c.start
                let shift: Time
                if let m = c.anchor, known.contains(m) { shift = by[m] ?? .zero } else {
                    // A shot that lands on this very track is beside it now, not under it.
                    shift = shots.shift(at: from).flatMap { $0.track == t.id ? nil : $0.by } ?? .zero
                }
                if shift != .zero { any = true }
                var there = c
                there.start = Time.max(.zero, (pushed ? from : c.start) + shift)
                loose.append((there, from))
            }
            guard any else { continue }
            // Where two meet, the later one makes room. Music and what the
            // person placed themselves stay where they are.
            loose.sort { ($0.clip.start, $0.was, $0.clip.id.raw) < ($1.clip.start, $1.was, $1.clip.id.raw) }
            let now = Dictionary(t.clips.map { ($0.id, $0.start) }, uniquingKeysWith: { a, _ in a })
            for (c, _) in loose {
                var c = c
                while let hit = full.overlapping(c.range).last { c.start = hit.end }
                full.clips.insert(c, at: full.firstClipIndex(startingAtOrAfter: c.start))
                if now[c.id] != c.start { out.clips[c.id.raw] = c.start }
            }
        }
        return out
    }

    /// Where the footage of each shot is after an edit.
    private struct Shots {
        let film: Track
        private let old: Project
        /// What is left of each shot, in the order of its footage, and the track it is on.
        private var pieces: [EntityID: [(clip: Clip, track: EntityID)]] = [:]

        /// Nil when the main track is as it was.
        init?(_ old: Project, _ new: Project, own: Set<EntityID>) {
            guard let film = old.tracks.first(where: { $0.kind == .main }), let now = new.tracks.first(where: { $0.id == film.id }), now.clips != film.clips else { return nil }
            (self.old, self.film) = (old, film)
            let index = Dictionary(film.clips.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            for t in new.tracks { for c in t.clips where index[c.id] != nil { pieces[c.id, default: []].append((c, t.id)) } }
            // The right half of a cut has a new id, and ends where its shot did.
            // The same footage can be there twice: it comes after what is left of its
            // neighbors, and is not from a shot that still has that part itself.
            var last = 0
            for c in now.clips {
                if let i = index[c.id] { if !own.contains(c.id) { last = i }; continue }
                guard !own.contains(c.id), let shot = film.clips[last...].first(where: { shot in
                    !(pieces[shot.id] ?? []).contains { $0.clip.sourceStart + Time(ticks: 1) < c.sourceEnd && c.sourceStart + Time(ticks: 1) < $0.clip.sourceEnd }
                        && shot.asset == c.asset && c.sourceStart >= shot.sourceStart && abs((c.sourceEnd - shot.sourceEnd).ticks) <= 1 && abs(c.speed / shot.speed - 1) < 0.001
                }) else { continue }
                pieces[shot.id, default: []].append((c, now.id))
            }
            for id in pieces.keys { pieces[id]!.sort { $0.clip.sourceStart < $1.clip.sourceStart } }
        }

        /// How far the moment shown at `t` moved, and the track it is on now.
        /// Nil: no shot is there, or nothing of it is left.
        func shift(at t: Time) -> (by: Time, track: EntityID)? {
            guard let i = film.clipIndex(containing: t) else { return nil }
            let shot = film.clips[i], off = Double((t - shot.start).ticks)
            guard let left = pieces[shot.id], let first = left.first else { return nil }
            let moment = Double(shot.sourceStart.ticks) + off * shot.speed
            // A moment that was cut off the end keeps its distance to what is before it.
            let (c, track) = left.last { Double($0.clip.sourceStart.ticks) <= moment + 0.5 } ?? first
            var at = Double(c.start.ticks) + (moment - Double(c.sourceStart.ticks)) / c.speed
            if Double(c.sourceStart.ticks) > moment + 0.5 {
                // It was cut off the start: then the shot's start is as near as it gets.
                at = max(at, Double(Time.min(t, c.start).ticks))
            }
            // A still that got longer at its start counts from 0 again, so its source says nothing.
            if c.sourceStart == .zero, c.duration > shot.duration, (try? old.asset(c.asset).isImage) == true {
                at = c.end == shot.end ? Double(t.ticks) : Double(c.start.ticks) + off
            }
            return (Time(ticks: Int64(at.rounded()) - t.ticks).snapped(to: old.settings.frameRate), track)
        }
    }
}
