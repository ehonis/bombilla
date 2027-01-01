/// Where a change to a project is, worked out from what it did: the clips it
/// added or changed, and the moment on the timeline the eye should go to.
///
/// The window moves an agent's playhead here while its run is in flight. It
/// looks at the two projects only, never at the names of the commands, so a
/// new command is placed without anyone teaching this about it.
public struct ChangeSpot: Equatable, Sendable {
    /// The earliest moment the change touched.
    public var time: Time
    /// Clips of the new project that were added or changed. Clips that only
    /// slid along when an earlier one changed are not here (`ProjectDiff`).
    public var clips: Set<EntityID>

    public init(time: Time, clips: Set<EntityID>) {
        self.time = time
        self.clips = clips
    }

    /// Nil when nothing on the timeline changed: a setting, the plan, a look
    /// that no clip uses.
    public init?(from old: Project, to new: Project) {
        let d = ProjectDiff(from: old, to: new)
        func byID(_ p: Project) -> [EntityID: Clip] {
            var out: [EntityID: Clip] = [:]
            for t in p.tracks { for c in t.clips { out[c.id] = c } }
            return out
        }
        let before = byID(old), after = byID(new)
        var points: [Time] = []
        for id in d.added { if let c = after[id] { points.append(c.start) } }
        for id in d.changed { if let o = before[id], let n = after[id] { points.append(Self.point(o, n)) } }
        // What went: where it was, which is where the cut closes when the gap does.
        for id in d.removed { if let o = before[id] { points.append(min(o.start, new.duration)) } }
        let oldMarkers = Dictionary(old.markers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for m in new.markers where oldMarkers[m.id] != m { points.append(m.time) }
        let markersKept = Set(new.markers.map(\.id))
        for m in old.markers where !markersKept.contains(m.id) { points.append(min(m.time, new.duration)) }
        let oldComments = Dictionary(old.comments.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for c in new.comments where oldComments[c.id] != c { points.append(new.place(of: c).range.start) }
        let commentsKept = Set(new.comments.map(\.id))
        for c in old.comments where !commentsKept.contains(c.id) { points.append(min(old.place(of: c).range.start, new.duration)) }
        guard let first = points.min() else { return nil }
        self.init(time: first, clips: d.added.union(d.changed))
    }

    /// The moment of one changed clip: the edge that moved, else its start.
    /// A start pulled in with the rest following keeps its place on the
    /// timeline, but what it shows starts later, so that is still its start.
    static func point(_ old: Clip, _ new: Clip) -> Time {
        if new.start != old.start { return new.start }
        if new.end != old.end, new.sourceStart == old.sourceStart { return new.end }
        return new.start
    }
}
