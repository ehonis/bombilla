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
            return finished(shift(lead, [], by: by, mouse: mouse, from: c.track, to: target, new, copies: copies, in: q))
        }
        // Cutting in: on the main track with the others right behind it, then the rest around them.
        let main = q.tracks.first { $0.id == target }?.kind == .main
        let block = main ? copies.filter { $0.track == c.track }.sorted { $0.clip.start < $1.clip.start } : [c]
        var at = start, put: [CopiedClip] = []
        for b in block { put.append(CopiedClip(track: target, clip: b.clip.at(at))); at = at + b.clip.duration }
        let cut = pasted(put, .insert, new)
        do { try cut.apply(to: &q) } catch { return Move(why: "They do not go together there") }
        let rest = copies.filter { k in !block.contains { $0.clip.id == k.clip.id } }, now = put.first { $0.clip.id == lead }?.clip.start ?? start
        guard !rest.isEmpty else { return finished(Move(commands: [cut], closesUp: apart(block.map(\.clip)))) }
        let after = shift(nil, [], by: now - c.clip.start, mouse: mouse, from: c.track, to: target, new.next, fixed: Set(block.map(\.clip.id)), copies: rest, in: q)
        if let why = after.why { return Move(why: why) }
        return finished(Move(commands: [cut] + after.commands, closesUp: apart(block.map(\.clip))))
    }

    /// Paste: the earliest clip at `t`, each on the track it was on, all as
    /// far apart as they were. `kinds` says what those tracks were, for one
    /// that is gone.
    ///
    /// Making room, what is in their way moves on. Only the main track has a
    /// say in the time: its clips go between others, never into one.
    public static func paste(_ copied: [CopiedClip], kinds: [EntityID: TrackKind], at t: Time, _ mode: Mode, looks: [Look] = [], ids new: IDs, in p: Project) -> Move {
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
        let by = mode == .overwrite ? t - first : distance(copies, t - first, in: q)
        var put = pasted(copies.map { CopiedClip(track: $0.track, clip: $0.clip.at($0.clip.start + by)) }, mode == .overwrite ? .overwrite : .push, new)
        put.looks = looks.isEmpty ? nil : looks
        return Move(commands: out + [put])
    }

    /// How far `copies` move so that they start `wanted` later and their first
    /// clip on the main track touches the one before it there. It goes to the
    /// place the time points at, or the next one that works for all of them:
    /// nothing starts before 0 s, and what has to start before the time itself
    /// finds its track free, so nothing there is moved. When there is none
    /// they stay where they were wanted, after the end of the main track.
    private static func distance(_ copies: [CopiedClip], _ wanted: Time, in p: Project) -> Time {
        guard let main = p.tracks.first(where: { $0.kind == .main }), !main.clips.isEmpty,
              let lead = copies.filter({ $0.track == main.id }).map(\.clip).min(by: { $0.start < $1.start }) else { return wanted }
        let want = lead.start + wanted, others = copies.filter { $0.track != main.id }
        let time = wanted + (copies.map(\.clip.start).min() ?? .zero)
        let from = room(want, lead.duration, mouse: want, among: main.clips, closed: true).index
        for i in from...main.clips.count {
            let by = (i > 0 ? main.clips[i - 1].end : .zero) - lead.start
            let works = others.allSatisfy { k in
                let c = k.clip.at(k.clip.start + by)
                return c.start >= time || c.start >= .zero && p.tracks.first { $0.id == k.track }?.overlapping(c.range).isEmpty == true
            }
            if works { return by }
        }
        return wanted
    }

    /// Duplicate: the copies go right behind the last of the clips.
    public static func duplicate(_ held: Set<EntityID>, _ mode: Mode, ids new: IDs, in p: Project) -> Move {
        let clips = p.copied(held)
        guard let end = clips.map(\.clip.end).max() else { return Move() }
        return paste(clips, kinds: [:], at: end, mode, ids: new, in: p)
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
