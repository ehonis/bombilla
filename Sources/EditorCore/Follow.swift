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
    /// Worked out for a whole gesture (`following(in:)`), so `prepare` leaves it
    /// alone. Only in memory: nothing an agent sends or the journal keeps says it.
    var settled = false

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
        guard decoder.userInfo[Time.argumentsKey] as? Bool != true else {
            throw DecodingError.typeMismatch(Bool.self, .init(codingPath: decoder.codingPath, debugDescription: "it is true or false; the new starts are worked out from the project, so leave them out"))
        }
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
    /// It makes room: clips in its way move on, and not only on the main track.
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
        guard let f = follow, f.on, !f.settled else { return }
        var g = Gesture(p)
        follow = (try? g.add(self)) == nil ? Follow() : g.follow()
    }
}

extension [any EditorCommand] {
    /// The same commands as one gesture of the person, with what lies on the
    /// shots they move going along. Every clip's new place is worked out once,
    /// from where it was before the first of them, and the last one that can
    /// move shots stores it. One that says itself whether anything follows keeps that.
    public func following(_ on: Bool = true, in p: Project) -> Self {
        func open(_ c: any EditorCommand) -> Bool { (c as? any FollowsShots).map { $0.follow?.settled ?? true } ?? false }
        guard on || contains(where: { ($0 as? any FollowsShots)?.follow?.settled == true }), let last = lastIndex(where: open) else { return self }
        var out = self, all = Follow(), g = Gesture(p)
        func settle(_ i: Int, _ f: Follow) {
            guard var c = out[i] as? any FollowsShots else { return }
            c.follow = f
            c.follow?.settled = true
            out[i] = c
        }
        for i in indices where open(self[i]) { settle(i, Follow(false)) }
        do {
            for i in 0...last {
                var c = out[i]
                try c.prepare(in: g.new)
                if let f = c as? any FollowsShots { try g.add(f) } else { try c.apply(to: &g.new) }
                // With the ids it gave the pieces of what it cut.
                if open(c) { out[i] = c }
            }
            all = g.follow()
        } catch {}   // They are done for real next, and then it is said.
        settle(last, all)
        return out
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
}
