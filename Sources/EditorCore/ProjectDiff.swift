/// What differs between two states of a project, clip by clip.
public struct ProjectDiff: Equatable, Sendable {
    public var added: Set<EntityID> = []
    public var removed: Set<EntityID> = []
    /// Clips with another length, source, place, look, cover, effect or sound.
    /// A clip that only slid along when an earlier one changed is not here.
    public var changed: Set<EntityID> = []

    public init(from old: Project, to new: Project) {
        struct Place { var clip: Clip, track: EntityID, before: Time, after: Time? }
        func places(_ p: Project) -> [EntityID: Place] {
            var out: [EntityID: Place] = [:]
            for t in p.tracks {
                for (i, c) in t.clips.enumerated() {
                    out[c.id] = Place(clip: c, track: t.id, before: c.start - (i > 0 ? t.clips[i - 1].end : .zero),
                                      after: i + 1 < t.clips.count ? t.clips[i + 1].start - c.end : nil)
                }
            }
            return out
        }
        let a = places(old), b = places(new)
        let oldLooks = Dictionary(old.looks.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        let looks = Set(new.looks.filter { oldLooks[$0.id] != $0 }.map(\.id))
        let covered = Set((old.covers.filter { !new.covers.contains($0) } + new.covers.filter { !old.covers.contains($0) }).map(\.asset))
        let read = Dictionary(old.media.map { ($0.id, $0.input) }, uniquingKeysWith: { x, _ in x })
        let reread = Set(new.media.filter { read[$0.id].map { [i = $0.input] in $0 != i } == true }.map(\.id))
        for (id, n) in b {
            guard let o = a[id] else { added.insert(id); continue }
            var same = o.clip
            (same.start, same.card) = (n.clip.start, n.clip.card)
            if same != n.clip || o.track != n.track || n.clip.look.map(looks.contains) == true
                || covered.contains(n.clip.asset) && !n.clip.uncovered || reread.contains(n.clip.asset) {
                changed.insert(id)
            } else if o.clip.start != n.clip.start, o.before != n.before, n.after == nil || o.after != n.after {
                changed.insert(id)   // moved by itself: the space on both sides is new
            }
        }
        removed = Set(a.keys.filter { b[$0] == nil })
    }
}
