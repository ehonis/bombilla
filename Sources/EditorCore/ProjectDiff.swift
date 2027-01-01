/// What differs between two states of a project, clip by clip.
public struct ProjectDiff: Equatable, Sendable {
    public var added: Set<EntityID> = []
    public var removed: Set<EntityID> = []
    /// Clips with another length, source, place, look, cover, effect or sound.
    /// A clip that only slid along when an earlier one changed is not here.
    public var changed: Set<EntityID> = []

    public init(from old: Project, to new: Project) {
        struct Place { var clip: Clip, track: EntityID, index: Int, look: EntityID?, before: Time, after: Time? }
        func places(_ p: Project) -> [EntityID: Place] {
            var out: [EntityID: Place] = [:]
            for t in p.tracks {
                for (i, c) in t.clips.enumerated() {
                    out[c.id] = Place(clip: c, track: t.id, index: i, look: c.look ?? t.look, before: c.start - (i > 0 ? t.clips[i - 1].end : .zero),
                                      after: i + 1 < t.clips.count ? t.clips[i + 1].start - c.end : nil)
                }
            }
            return out
        }
        let a = places(old), b = places(new)
        for track in new.tracks {
            let kept = track.clips.compactMap { c -> (id: EntityID, index: Int)? in
                guard let old = a[c.id], old.track == track.id else { return nil }
                return (c.id, old.index)
            }
            if zip(kept, kept.dropFirst()).contains(where: { earlier, later in earlier.index > later.index }) {
                changed.formUnion(Self.reordered(kept))
            }
        }
        let oldLooks = Dictionary(old.looks.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        let looks = Set(new.looks.filter { oldLooks[$0.id] != $0 }.map(\.id))
        let covered = Set((old.covers.filter { !new.covers.contains($0) } + new.covers.filter { !old.covers.contains($0) }).map(\.asset))
        let read = Dictionary(old.media.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        let reread = Set(new.media.filter { asset in
            guard let was = read[asset.id] else { return false }
            return was.input != asset.input || was.layer != asset.layer
        }.map(\.id))
        for (id, n) in b {
            guard let o = a[id] else { added.insert(id); continue }
            var same = o.clip
            (same.start, same.card) = (n.clip.start, n.clip.card)
            if same != n.clip || o.track != n.track || o.look != n.look || n.look.map(looks.contains) == true
                || covered.contains(n.clip.asset) && !n.clip.uncovered || reread.contains(n.clip.asset) {
                changed.insert(id)
            } else if o.clip.start != n.clip.start, o.before != n.before, n.after == nil || o.after != n.after {
                changed.insert(id)   // moved by itself: the space on both sides is new
            }
        }
        removed = Set(a.keys.filter { b[$0] == nil })
    }

    /// Keep the longest sequence still in its original order. On ties keep
    /// the lower old indices, so a swap lights the earlier landing.
    private static func reordered(_ kept: [(id: EntityID, index: Int)]) -> Set<EntityID> {
        var tails: [Int] = [], previous = Array(repeating: -1, count: kept.count)
        for i in kept.indices {
            var lo = 0, hi = tails.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if kept[tails[mid]].index < kept[i].index { lo = mid + 1 } else { hi = mid }
            }
            if lo > 0 { previous[i] = tails[lo - 1] }
            if lo == tails.count { tails.append(i) } else { tails[lo] = i }
        }
        var moved = Set(kept.map(\.id)), i = tails.last ?? -1
        while i >= 0 {
            moved.remove(kept[i].id)
            i = previous[i]
        }
        return moved
    }
}
