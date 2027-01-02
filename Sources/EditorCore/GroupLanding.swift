extension Landing {
    /// On a destination track, clips that touch push their neighbors just once.
    private struct Span {
        var track: Int
        var start, end: Time
    }

    /// Held clips of two tracks that come down on one, each over the other, go
    /// side by side there in their order. On Main they do in any case.
    static func lined(_ moving: [(clip: Clip, to: Int)], main: Int?) -> [(clip: Clip, to: Int)] {
        var out = moving, ends: [Int: Time] = [:]
        for i in moving.indices.sorted(by: { (moving[$0].clip.start, $0) < (moving[$1].clip.start, $1) }) where moving[i].to != main {
            if let end = ends[moving[i].to], out[i].clip.start < end { out[i].clip.start = end }
            ends[moving[i].to] = out[i].clip.end
        }
        return out
    }

    /// How far a group held `wanted` away from where it was goes, so that none
    /// of it starts inside another clip. Without a `pull` it takes the nearest
    /// place where it fits; with one only as far as that, and further away it
    /// stays at the mouse and what is in the way moves on. What is in `staying`
    /// does not: no held clip comes down on it, and when there is no place left
    /// for that the answer is nil. So it is when something of it goes on Main and no cut
    /// works: beside a cut it would leave black. Pushed off their place by it, clips don't go back to `home`:
    /// that would look as if nothing could be done.
    static func nearest(_ wanted: Time, moving: [(clip: Clip, to: Int)], among others: [Track], main: Int?, pull: Time? = nil, staying: Set<EntityID> = [], home: Time? = nil) -> Time? {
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
        var still: [Int: [Clip]] = [:]
        for i in Set(spans.map(\.track)) where !staying.isEmpty { still[i] = others[i].clips.filter { staying.contains($0.id) } }
        /// What stays and is in the way of `span`.
        func hits(_ span: Span, _ by: Time) -> [Clip] { still[span.track]?.filter { $0.start < span.end + by && $0.end > span.start + by } ?? [] }
        let blocked = spans.contains { !hits($0, target).isEmpty }
        // A drop at the end means append. A title in the way makes room,
        // just as it does at the front, without adding black to the film.
        if let film {
            let end = (others[film.track].clips.last?.end ?? .zero) - film.start
            if target >= end, !spans.contains(where: { !hits($0, end).isEmpty }) { return end }
            if target == .zero - film.start, !blocked { return target }
        }

        // On each side of a collision jump straight to its boundary. On Main
        // the only choices are zero and the ends of the remaining clips.
        func search(later: Bool, mainOnly: Bool, pushing: Bool) -> Time? {
            var by = target
            while by >= floor {
                var next = by
                for span in spans {
                    let at = span.start + by, lane = others[span.track]
                    if let c = later ? hits(span, by).last : hits(span, by).first {
                        next = (later ? c.end : c.start - (span.end - span.start)) - span.start
                        break
                    }
                    if mainOnly, span.track != main { continue }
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
                if next == by, blocked, film != nil, by == home { next = by + Time(ticks: later ? 1 : -1) }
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
        return fits ?? closest(mainOnly: true) ?? (blocked || film != nil ? nil : target)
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
        for key in held { _ = try p.locate(clip: key) }
        // In the order of the tracks, as in a drag: it decides between two that start together.
        var moving = p.tracks.indices.flatMap { i in p.tracks[i].clips.filter { held.contains($0.id) }.map { (clip: $0, to: i == own ? goal : i) } }
        let main = others.firstIndex { $0.kind == .main }
        // As in a drag, separated clips on Main land side by side.
        let block = moving.indices.filter { moving[$0].to == main }.sorted { (moving[$0].clip.start, $0) < (moving[$1].clip.start, $1) }
        for (a, b) in zip(block, block.dropFirst()) { moving[b].clip.start = moving[a].clip.end }
        // Pack around the requested clip so the other tracks keep their distance to it.
        if let lead = block.first(where: { moving[$0].clip.id == id }) {
            let shift = p.tracks[own].clips[index].start - moving[lead].clip.start
            for i in block { moving[i].clip.start = moving[i].clip.start + shift }
        }
        moving = Landing.lined(moving, main: main)
        let positions = Dictionary(uniqueKeysWithValues: moving.map { ($0.clip.id, $0.clip.start) })
        let staying = follow?.on == true && follow?.settled == false ? p.staying(besides: held).clips : []
        guard let by = Landing.nearest(start - positions[id]!, moving: moving, among: others, main: main, staying: staying, home: .zero) else {
            throw EditorError.invalid("with follow, music and what is anchored with it stay, and there is no place on the main track where these clips don't come down on it; move fewer clips, or leave out follow", parameter: "along")
        }
        // The hole they leave on Main is the nearest place again. Without a word the agent would take it for done.
        let same = ripple != true && !block.isEmpty && goal == own && held.allSatisfy { key in (try? p.locate(clip: key)).map { p.tracks[$0.track].clips[$0.clip].start == positions[key]! + by } == true }
        if same, start != p.tracks[own].clips[index].start {
            throw EditorError.invalid("nothing would move: the nearest place where they fit together is where they are. Pass ripple: true to let the main track close up behind them, or another start", parameter: "start")
        }
        start = positions[id]! + by
        starts = along.map { positions[$0]! + by }
    }
}
