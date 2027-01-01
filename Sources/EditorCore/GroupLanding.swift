extension Landing {
    /// Find the closest shift that works on every track. On each side of a
    /// collision we can jump straight to its boundary, even on a long film.
    /// As for one clip, the front of a gap can push what won't fit.
    static func nearest(_ wanted: Time, moving: [(clip: Clip, to: Int)], among others: [Track], main: Int?) -> Time {
        guard let first = moving.map(\.clip.start).min() else { return wanted }
        let floor = Time.zero - first, target = max(wanted, floor)
        let anchor = moving.first { $0.to == main }?.clip
        func search(later: Bool) -> Time? {
            var by = target
            while by >= floor {
                var next = by
                for (clip, to) in moving {
                    if to == main && clip.id != anchor?.id { continue }
                    let at = clip.start + by
                    let lane = others[to]
                    let i = lane.firstClipIndex(endingAfter: at)
                    guard i < lane.clips.count else { continue }
                    let before = i == 0 ? Time.zero : lane.clips[i - 1].end
                    let obstacle = lane.clips[i]
                    let left = to == main ? before : max(before, obstacle.start - clip.duration)
                    if at > left {
                        next = (later ? obstacle.end : left) - clip.start
                        break
                    }
                }
                if next == by { return by }
                by = next
            }
            return nil
        }
        let right = search(later: true) ?? target
        guard right != target, let left = search(later: false) else { return right }
        return target - left <= right - target ? left : right
    }
}

extension MoveClip {
    /// Explicit starts (including previously prepared moves) are authoritative.
    mutating func prepareGroup(in p: Project) throws {
        guard mode == .push, starts == nil, let along, !along.isEmpty else { return }
        let (own, ci) = try p.locate(clip: id), lead = p.tracks[own].clips[ci]
        let goal = try track.map { try p.trackIndex($0) } ?? own
        let held = Set([id] + along)
        var others = p.tracks
        for i in others.indices { others[i].remove(held, ripple: ripple == true && others[i].kind == .main) }
        let moving = try ([id] + along).map { key -> (clip: Clip, to: Int) in
            let (i, k) = try p.locate(clip: key)
            return (p.tracks[i].clips[k], i == own ? goal : i)
        }
        let by = Landing.nearest(start - lead.start, moving: moving, among: others, main: nil)
        start = lead.start + by
        starts = moving.dropFirst().map { $0.clip.start + by }
    }
}
