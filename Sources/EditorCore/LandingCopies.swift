extension Project {
    /// Clips as the clipboard holds them. On a sound track they are without
    /// what only a picture has: it does nothing there, and `clip.paste` takes none of it.
    public func copied(_ ids: Set<EntityID>) -> [CopiedClip] {
        tracks.flatMap { t in t.clips.filter { ids.contains($0.id) }.map { CopiedClip(track: t.id, clip: t.kind == .audio ? $0.soundOnly : $0) } }
    }
}

/// Copies that land: a drag that began with ⌥, paste and duplicate. A drag
/// follows the same rules as a clip that is moved, and leaves nothing behind.
extension Landing {
    /// Clips as they are, with new ids: the same ones for the whole drag.
    public static func copies(of held: Set<EntityID>, ids new: IDs, in p: Project) -> [CopiedClip] {
        renamed(p.copied(held), new)
    }

    private static func renamed(_ clips: [CopiedClip], _ new: IDs) -> [CopiedClip] {
        clips.enumerated().map { i, k in
            var k = k
            k.clip.id = EntityID("clip_\(new.seed)_c\(i)")
            return k
        }
    }

    /// The commands that put `copies` down so that `lead` starts at `start`.
    /// Those of its track go to `lane` with it, the others to their own.
    public static func put(_ copies: [CopiedClip], lead: EntityID, to start: Time, mouse: Time, lane: Lane, _ way: Way, ids new: IDs, in p: Project) -> Move {
        guard let c = copies.first(where: { $0.clip.id == lead }) else { return Move() }
        var q = p, out: [any EditorCommand] = [], target = c.track
        switch lane {
        case .locked: return Move()
        case .new(let kind):
            target = new.track(kind)
            out.append(AddTrack(kind: kind, id: target))
            q.tracks.append(Track(id: target, kind: kind, name: ""))
        case .track(let t): target = t
        }
        // None of them goes before 0 s.
        let start = Time.max(start, c.clip.start - (copies.map(\.clip.start).min() ?? .zero)), by = start - c.clip.start
        func finished(_ done: Move) -> Move {
            var done = done
            guard !done.commands.isEmpty else { return done }
            done.commands = out + done.commands
            return done
        }
        if way.mode == .overwrite {
            return finished(Move(commands: [pasted(copies.map { k in CopiedClip(track: k.track == c.track ? target : k.track, clip: k.clip.at(k.clip.start + by)) }, .overwrite, new)]))
        }
        guard way.exact else {
            return finished(shift(lead, [], by: by, mouse: mouse, from: c.track, to: target, new, copies: copies, pull: way.pull, follows: way.follows, in: q))
        }
        // Cutting in, as when clips are moved (`move`), but a copy leaves no hole to close. All that
        // lands on the main track goes in there side by side, whichever of them the mouse has.
        let film = q.tracks.first { $0.kind == .main }?.id
        func goal(_ k: CopiedClip) -> EntityID { k.track == c.track ? target : k.track }
        let block = copies.enumerated().filter { goal($0.element) == film }.sorted { ($0.element.clip.start, $0.offset) < ($1.element.clip.start, $1.offset) }.map(\.element.clip)
        var shift = by, put: [CopiedClip] = []
        // A title is picked up as the shot it lies on would be.
        if let film, let shot = block.first(where: { $0.id == lead }) ?? block.first(where: { $0.range.contains(c.clip.start) }) ?? block.first {
            var at = shot.start + by
            for b in block { put.append(CopiedClip(track: film, clip: b.at(at))); at = at + b.duration }
            shift = put.first { $0.clip.id == shot.id }!.clip.start - shot.start
        }
        // The rest keeps its distance, the one in the hand first.
        let rest = (copies.filter { $0.clip.id == lead } + copies.filter { $0.clip.id != lead }).filter { goal($0) != film }.map { CopiedClip(track: goal($0), clip: $0.clip.at($0.clip.start + shift)) }
        if !block.isEmpty {
            if way.follows, let why = blocked((put + rest).map { ($0.track, $0.clip) }, by: q.staying(besides: []).clips, in: q) { return Move(why: why) }
            // Only the film is cut in two. On the other tracks they make room whole.
            return finished(Move(commands: [pasted(put, .insert, new)] + (rest.isEmpty ? [] : [pasted(rest, .push, new.next)]), closesUp: apart(block)))
        }
        put = rest
        if way.follows {
            switch fit(put.map { ($0.track, $0.clip) }, besides: [], at: start, on: target, ids: new, in: q) {
            case .no(let why): return Move(why: why)
            case .everything: break
            case .beside(let split): return finished(Move(commands: split + [pasted(put, .push, new)]))
            }
        }
        return finished(Move(commands: [pasted(put, .insert, new)]))
    }

    /// Paste: the earliest clip at `t`, each on the track it was on, all as
    /// far apart as they were. `kinds` says what those tracks were, for one
    /// that is gone.
    ///
    /// Making room, what is in their way moves on. Only the main track has a
    /// say in the time: its clips go between others, never into one. With
    /// `follows` what stays when shots move (`Way.follows`) is not moved on
    /// either: they go to the next place that is free of it, and `aside` says so.
    public static func paste(_ copied: [CopiedClip], kinds: [EntityID: TrackKind], at t: Time, _ mode: Mode, looks: [Look] = [], follows: Bool = false, ids new: IDs, in p: Project) -> Move {
        guard let first = copied.map(\.clip.start).min() else { return Move() }
        var q = p, out: [any EditorCommand] = [], goes: [EntityID: EntityID] = [:], copies = renamed(copied, new)
        let theirs = Set(copied.map(\.track))
        for id in theirs.sorted() {
            if let own = p.tracks.first(where: { $0.id == id }) {
                if own.locked { return Move(why: "\(own.name) is locked") }
                continue
            }
            // Gone since, or never in this version. There is one main track.
            let kind = kinds[id] ?? .overlay, clips = copied.filter { $0.track == id }.map { $0.clip.at($0.clip.start - first + t) }
            if kind == .main, let main = q.tracks.first(where: { $0.kind == .main }) {
                if main.locked { return Move(why: "\(main.name) is locked") }
                goes[id] = main.id
                continue
            }
            // Another one like it that is free there, else a new one.
            if let free = q.tracks.first(where: { k in k.kind == kind && !k.locked && !theirs.contains(k.id) && !goes.values.contains(k.id) && clips.allSatisfy { k.overlapping($0.range).isEmpty } }) {
                goes[id] = free.id
                continue
            }
            let made = EntityID("track_\(new.seed)_\(goes.count)")
            goes[id] = made
            out.append(AddTrack(kind: kind, id: made))
            q.tracks.append(Track(id: made, kind: kind, name: ""))
        }
        for i in copies.indices { copies[i].track = goes[copies[i].track] ?? copies[i].track }
        var by = t - first, aside: String?
        if mode == .makeRoom {
            let main = q.tracks.first { $0.kind == .main }, shots = main.map { m in copies.contains { $0.track == m.id } } ?? false
            // The sound of a shot goes along when shots make room, and else stays like music.
            let staying = !follows ? [] : q.staying(besides: []).clips.union(shots ? [] : q.inStep(besides: []))
            func inTheWay(_ by: Time, of some: [CopiedClip]? = nil, _ counts: (Clip) -> Bool) -> (clip: Clip, past: Time)? {
                for k in some ?? copies {
                    if let c = q.tracks.first(where: { $0.id == k.track })?.overlapping(k.clip.at(k.clip.start + by).range).last(where: counts) { return (c, c.end - k.clip.start) }
                }
                return nil
            }
            func stays(_ c: Clip) -> Bool { staying.contains(c.id) }
            if let main, !main.clips.isEmpty, shots {
                guard let there = distance(copies, by, in: q, free: { inTheWay($0, stays) == nil }) else {
                    return Move(why: inTheWay(by, stays).map { Self.stays($0.clip, in: q) } ?? "They do not fit there")
                }
                if there.by != there.asked {
                    // What starts before the time itself moves nothing (`distance`).
                    let ahead = copies.filter { $0.track != main.id && $0.clip.start + there.asked < t }, early = ahead.first { $0.clip.start + there.asked < .zero }
                    aside = (inTheWay(there.asked, stays) ?? inTheWay(there.asked, of: ahead) { _ in true }).map { "\(name($0.clip, in: q)) is in the way" }
                        ?? early.map { "\(name($0.clip, in: q)) would start before 0 s" }
                }
                by = there.by
            } else {
                aside = inTheWay(by, stays).map { "\(name($0.clip, in: q)) is in the way" }
                while let (_, past) = inTheWay(by, stays) { by = past }
            }
        }
        var put = pasted(copies.map { CopiedClip(track: $0.track, clip: $0.clip.at($0.clip.start + by)) }, mode == .overwrite ? .overwrite : .push, new)
        put.looks = looks.isEmpty ? nil : looks
        return Move(commands: out + [put], aside: aside)
    }

    /// How far `copies` move so that they start `wanted` later and their first
    /// clip on the main track touches the one before it there. It goes to the
    /// place the time points at, or the next one that works for all of them:
    /// nothing starts before 0 s, and what has to start before the time itself
    /// finds its track free, so nothing there is moved. When there is none
    /// they stay where they were wanted, after the end of the main track.
    /// Nil when what stays is in the way at every cut (`free`). `asked` is the
    /// place the time points at, whether it worked or not.
    private static func distance(_ copies: [CopiedClip], _ wanted: Time, in p: Project, free: (Time) -> Bool) -> (by: Time, asked: Time)? {
        guard let main = p.tracks.first(where: { $0.kind == .main }), !main.clips.isEmpty,
              let lead = copies.filter({ $0.track == main.id }).map(\.clip).min(by: { $0.start < $1.start }) else { return (wanted, wanted) }
        let want = lead.start + wanted, others = copies.filter { $0.track != main.id }
        let time = wanted + (copies.map(\.clip.start).min() ?? .zero)
        let from = room(want, lead.duration, mouse: want, among: main.clips, closed: true).index
        func cut(_ i: Int) -> Time { (i > 0 ? main.clips[i - 1].end : .zero) - lead.start }
        for i in from...main.clips.count {
            let by = cut(i)
            let works = others.allSatisfy { k in
                let c = k.clip.at(k.clip.start + by)
                return c.start >= time || c.start >= .zero && p.tracks.first { $0.id == k.track }?.overlapping(c.range).isEmpty == true
            }
            if works, free(by) { return (by, cut(from)) }
        }
        if free(wanted) { return (wanted, cut(from)) }
        return (0..<from).reversed().map(cut).first { by in
            free(by) && copies.allSatisfy { $0.clip.start + by >= .zero }
        }.map { ($0, cut(from)) }
    }

    /// Duplicate: the copies go right behind the last of the clips.
    public static func duplicate(_ held: Set<EntityID>, _ mode: Mode, follows: Bool = false, ids new: IDs, in p: Project) -> Move {
        let clips = p.copied(held)
        guard let end = clips.map(\.clip.end).max() else { return Move() }
        return paste(clips, kinds: [:], at: end, mode, follows: follows, ids: new, in: p)
    }

    /// The looks of pasted clips that this version has with other values, by
    /// name: it keeps its own, so the clips do not look as they did.
    public static func changed(_ looks: [Look], in p: Project) -> [String] {
        looks.compactMap { l in
            guard let own = p.looks.first(where: { $0.id == l.id }) else { return nil }
            var was = l
            was.name = own.name
            return was == own ? nil : own.name
        }
    }

    static func pasted(_ clips: [CopiedClip], _ mode: PlacementMode, _ new: IDs) -> PasteClips {
        var c = PasteClips(clips: clips, mode: mode)
        c.idSeed = new.seed
        return c
    }
}

extension Landing.IDs {
    /// For a second command of the same drag.
    var next: Self {
        var n = self
        n.seed += "n"
        return n
    }
}

extension Clip {
    func at(_ t: Time) -> Clip {
        var c = self
        c.start = t
        return c
    }
}
