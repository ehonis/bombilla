/// Copies that land: a drag that began with ⌥, paste and duplicate. They
/// follow the same rules as a clip that is moved, and leave nothing behind.
extension Landing {
    /// Clips as they are, with new ids: the same ones for the whole drag.
    public static func copies(of held: Set<EntityID>, ids new: IDs, in p: Project) -> [CopiedClip] {
        renamed(p.tracks.flatMap { t in t.clips.filter { held.contains($0.id) }.map { CopiedClip(track: t.id, clip: $0) } }, new)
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
    public static func put(_ copies: [CopiedClip], lead: EntityID, to start: Time, mouse: Time, lane: Lane, _ way: Way, ids new: IDs, looks: [Look] = [], in p: Project) -> Move {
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
            // The first of them brings the looks this version does not have.
            if !looks.isEmpty, var first = done.commands[0] as? PasteClips { first.looks = looks; done.commands[0] = first }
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

    /// Paste: the earliest clip at `t`, each on the track it was on. `kinds`
    /// says what those tracks were, for one that is gone.
    public static func paste(_ copied: [CopiedClip], kinds: [EntityID: TrackKind], at t: Time, _ mode: Mode, looks: [Look] = [], ids new: IDs, in p: Project) -> Move {
        guard let first = copied.map(\.clip.start).min() else { return Move() }
        var q = p, out: [any EditorCommand] = [], goes: [EntityID: EntityID] = [:], copies = renamed(copied, new)
        let theirs = Set(copied.map(\.track))
        for id in theirs.sorted() {
            if let own = p.tracks.first(where: { $0.id == id }) {
                if own.locked { return Move(why: "\(own.name) is locked") }
                continue
            }
            // Gone since, or never in this version: another one like it that is free there, else a new one.
            let kind = kinds[id] ?? .overlay, clips = copied.filter { $0.track == id }.map { $0.clip.at($0.clip.start - first + t) }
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
        // On the main track clips go between others, which decides for the rest.
        let sorted = copies.sorted { $0.clip.start < $1.clip.start }
        guard let lead = sorted.first(where: { k in q.tracks.contains { $0.id == k.track && $0.kind == .main } }) ?? sorted.first else { return Move() }
        let want = lead.clip.start - first + t
        var done = put(copies, lead: lead.clip.id, to: want, mouse: want, lane: .track(lead.track), Way(mode), ids: new, looks: looks, in: q)
        if !done.commands.isEmpty { done.commands = out + done.commands }
        return done
    }

    /// Duplicate: the copies go right behind the last of the clips.
    public static func duplicate(_ held: Set<EntityID>, _ mode: Mode, ids new: IDs, in p: Project) -> Move {
        let clips = p.tracks.flatMap { t in t.clips.filter { held.contains($0.id) }.map { CopiedClip(track: t.id, clip: $0) } }
        guard let end = clips.map(\.clip.end).max() else { return Move() }
        return paste(clips, kinds: [:], at: end, mode, ids: new, in: p)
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
