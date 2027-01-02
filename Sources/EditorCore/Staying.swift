extension Project {
    /// What doesn't go along when shots move: clips that are in the way from
    /// the start, and the markers they hold.
    struct Staying: Equatable {
        var clips = Set<EntityID>(), markers = Set<EntityID>()
    }

    /// Music, a frame or a logo over the whole film, and what is anchored to
    /// the same marker as something that can't go: a marker and its clips go
    /// together or not at all. `held` goes where the hand puts it, and the
    /// tracks in `leaving` are moved by the edit itself.
    func staying(besides held: Set<EntityID>, leaving: Set<EntityID> = []) -> Staying {
        var out = Staying()
        guard let film = tracks.first(where: { $0.kind == .main }) else { return out }
        let others = tracks.filter { $0.id != film.id && !leaving.contains($0.id) }
        for t in others {
            for c in t.clips where !held.contains(c.id) {
                let lasts = film.outlasted(by: c, sound: t.kind == .audio, frame: settings.frameRate.frameDuration)
                if lasts { out.clips.insert(c.id) }
                if lasts || t.locked, let m = c.anchor { out.markers.insert(m) }
            }
        }
        guard !out.markers.isEmpty else { return out }
        for t in others { for c in t.clips where !held.contains(c.id) { if let m = c.anchor, out.markers.contains(m) { out.clips.insert(c.id) } } }
        return out
    }
}

extension Project {
    /// The sounds that run in step with a shot of their own. They go with it,
    /// and where no shot moves they stay as music does.
    func inStep(besides held: Set<EntityID>) -> Set<EntityID> {
        guard let film = tracks.first(where: { $0.kind == .main }) else { return [] }
        let frame = settings.frameRate.frameDuration
        return Set(tracks.lazy.filter { $0.kind == .audio }.flatMap(\.clips).filter { !held.contains($0.id) && film.shot(of: $0, frame: frame) != nil }.map(\.id))
    }
}

extension Track {
    /// The clips under a range, by index.
    private func under(_ r: TimeRange) -> Range<Int> {
        let i = firstClipIndex(endingAfter: r.start)
        return i..<Swift.max(i, firstClipIndex(startingAtOrAfter: r.end))
    }

    /// On the main track: whether `c`, from another one, belongs to no single
    /// shot. A sound does when it lies under more than one or is longer than its
    /// own, unless it is that shot's; a picture when it is over the whole film.
    func outlasted(by c: Clip, sound: Bool, frame: Time) -> Bool {
        guard sound else { return clips.count > 1 && c.start <= clips[0].start && c.end >= end }
        let some = under(c.range)
        guard some.count > 1 || some.first.map({ c.duration > clips[$0].duration }) == true else { return false }
        return shot(of: c, frame: frame) == nil
    }

    /// The one shot under a sound that it runs in step with: its own sound,
    /// taken off and cut to start before it or end after it. None when several do.
    func shot(of c: Clip, frame: Time) -> Int? {
        let own = under(c.range).filter { i in
            let s = clips[i]
            guard s.asset == c.asset, abs(c.speed / s.speed - 1) < 0.001 else { return false }
            return abs(Double((c.start - s.start).ticks) - Double((c.sourceStart - s.sourceStart).ticks) / s.speed) <= Double(frame.ticks)
        }
        return own.count == 1 ? own[0] : nil
    }
}
