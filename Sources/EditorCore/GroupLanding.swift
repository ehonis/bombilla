extension Landing {
    /// On a destination track, clips that touch push their neighbors just once.
    private struct Span {
        var track: Int
        var start, end: Time
    }

    /// How far a group held `wanted` away from where it was goes, so that none
    /// of it starts inside another clip. Without a `pull` it takes the nearest
    /// place where it fits; with one only as far as that, and further away it
    /// stays at the mouse and what is in the way moves on.
    static func nearest(_ wanted: Time, moving: [(clip: Clip, to: Int)], among others: [Track], main: Int?, pull: Time? = nil) -> Time {
        var spans: [Span] = []
        let arrivals = moving.map { Span(track: $0.to, start: $0.clip.start, end: $0.clip.end) }
        for span in arrivals.sorted(by: { ($0.track, $0.start) < ($1.track, $1.start) }) {
            if let last = spans.last, last.track == span.track, last.end == span.start {
                spans[spans.count - 1].end = span.end
            } else { spans.append(span) }
        }
        guard let first = spans.map(\.start).min() else { return wanted }
        let floor = Time.zero - first, target = max(wanted, floor)
        let film = spans.first { $0.track == main }
        // A drop at the end means append. A title in the way makes room,
        // just as it does at the front, without adding black to the film.
        if let film {
            let end = (others[film.track].clips.last?.end ?? .zero) - film.start
            if target >= end { return end }
            if target == .zero - film.start { return target }
        }

        // On each side of a collision jump straight to its boundary. On Main
        // the only choices are zero and the ends of the remaining clips.
        func search(later: Bool, mainOnly: Bool, pushing: Bool) -> Time? {
            var by = target
            while by >= floor {
                var next = by
                for span in spans where !mainOnly || span.track == main {
                    let at = span.start + by, lane = others[span.track]
                    let i = lane.firstClipIndex(endingAfter: at)
                    let before = i == 0 ? Time.zero : lane.clips[i - 1].end
                    if i == lane.clips.count {
                        if span.track != main || at == before { continue }
                        if later { return nil }
                        next = before - span.start
                        break
                    }
                    let obstacle = lane.clips[i]
                    let left = span.track == main ? before : pushing ? obstacle.start : max(before, obstacle.start - (span.end - span.start))
                    if at > left {
                        next = (later ? obstacle.end : left) - span.start
                        break
                    }
                }
                if next == by { return by }
                by = next
            }
            return nil
        }
        func closest(mainOnly: Bool, pushing: Bool = false) -> Time? {
            let right = search(later: true, mainOnly: mainOnly, pushing: pushing)
            guard right != target, let left = search(later: false, mainOnly: mainOnly, pushing: pushing) else { return right }
            guard let right else { return left }
            return target - left <= right - target ? left : right
        }
        let fits = closest(mainOnly: false)
        if let pull, fits.map({ max($0, target) - min($0, target) > pull }) ?? true, let here = closest(mainOnly: false, pushing: true) { return here }
        return fits ?? closest(mainOnly: true) ?? target
    }
}

extension MoveClip {
    /// Explicit starts (including previously prepared moves) are authoritative.
    mutating func prepareGroup(in p: Project) throws {
        guard mode == .push, starts == nil, let along, !along.isEmpty else { return }
        let (own, index) = try p.locate(clip: id)
        let goal = try track.map { try p.trackIndex($0) } ?? own
        let held = Set([id] + along)
        var others = p.tracks
        for i in others.indices { others[i].remove(held, ripple: ripple == true && others[i].kind == .main) }
        var moving = try held.sorted().map { key -> (clip: Clip, to: Int) in
            let (i, k) = try p.locate(clip: key)
            return (p.tracks[i].clips[k], i == own ? goal : i)
        }
        let main = others.firstIndex { $0.kind == .main }
        // As in a drag, separated clips on Main land side by side.
        let block = moving.indices.filter { moving[$0].to == main }.sorted { moving[$0].clip.start < moving[$1].clip.start }
        for (a, b) in zip(block, block.dropFirst()) { moving[b].clip.start = moving[a].clip.end }
        // Pack around the requested clip so the other tracks keep their distance to it.
        if let lead = block.first(where: { moving[$0].clip.id == id }) {
            let shift = p.tracks[own].clips[index].start - moving[lead].clip.start
            for i in block { moving[i].clip.start = moving[i].clip.start + shift }
        }
        let positions = Dictionary(uniqueKeysWithValues: moving.map { ($0.clip.id, $0.clip.start) })
        let by = Landing.nearest(start - positions[id]!, moving: moving, among: others, main: main)
        start = positions[id]! + by
        starts = along.map { positions[$0]! + by }
    }
}
