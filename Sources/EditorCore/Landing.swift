/// Where something held over the timeline lands, and the commands that put it
/// there: a clip already on it, or files from the library or Finder. The
/// window shows the result of these commands while the mouse moves and
/// applies the same ones when it lets go.
public enum Landing {
    /// How a clip that lands treats the ones already there.
    public enum Mode: String, Codable, Sendable, CaseIterable {
        /// It goes between clips, and those after it move along.
        case makeRoom
        /// It covers what is there; nothing moves.
        case overwrite

        public var other: Mode { self == .makeRoom ? .overwrite : .makeRoom }
    }

    /// How the person holds it.
    public struct Way: Equatable, Sendable {
        public var mode: Mode
        /// Go in exactly at the mouse, cutting the clip there in two.
        public var exact: Bool

        public init(_ mode: Mode = .makeRoom, exact: Bool = false) { (self.mode, self.exact) = (mode, exact) }
    }

    /// What is under the mouse, from top to bottom.
    public enum Place: Equatable, Sendable {
        /// Over the top picture track.
        case above
        case track(EntityID)
        /// Under the last sound track.
        case below
    }

    /// The track it goes on.
    public enum Lane: Equatable, Sendable {
        case track(EntityID)
        case new(TrackKind)
        /// The mouse points at a track that takes no edits.
        case locked(EntityID)
    }

    /// The ids of what a drag makes. They are kept for the whole drag, so what
    /// is shown keeps its identity from one move of the mouse to the next.
    public struct IDs: Sendable {
        public var overlay = EntityID.random("track"), sound = EntityID.random("track")
        public var seed = IDGenerator.newSeed()

        public init() {}
        public func track(_ kind: TrackKind) -> EntityID { kind == .audio ? sound : overlay }
    }

    /// The lane for a picture or a sound held at `place`. What does not fit
    /// under the mouse stays on its `own` track, or goes to the nearest one
    /// that takes it: a title or a still, which lies `over` the film, to a
    /// track over the main one, so it never pushes the film apart.
    public static func lane(sound: Bool, at place: Place, over: Bool = false, own: EntityID? = nil, in p: Project) -> Lane {
        func takes(_ t: Track) -> Bool { (t.kind == .audio) == sound }
        if case .track(let id) = place, let t = p.tracks.first(where: { $0.id == id }), takes(t) {
            return t.locked ? .locked(id) : .track(id)
        }
        let kind: TrackKind = sound ? .audio : .overlay
        if place == (sound ? .below : .above) { return .new(kind) }
        if let t = p.tracks.first(where: { $0.id == own }), takes(t), !t.locked { return .track(t.id) }
        // Sound tracks lie under the pictures, so the nearest of either kind is the first.
        return p.tracks.first { takes($0) && !$0.locked && !(over && $0.kind == .main) }.map { .track($0.id) } ?? .new(kind)
    }

    // MARK: making room

    /// Where a clip held at `want` goes among `others`, and before which of
    /// them. `mouse` picks the place: over the first half of a clip it goes
    /// before that clip, over the second half after it, between clips it goes
    /// in there. Room that is there is used first: a clip that fits goes in
    /// without moving anything, a longer one starts at the front of the gap.
    /// `closed`: it touches the clip before it, as on the main track, where a
    /// hole is black film.
    static func room(_ want: Time, _ length: Time, mouse: Time, among others: [Clip], closed: Bool) -> (index: Int, start: Time) {
        var i = others.firstIndex { mouse < $0.end } ?? others.count
        if i < others.count, mouse >= others[i].start + Time(ticks: others[i].duration.ticks / 2) { i += 1 }
        return (i, start(want, length, before: i, among: others, closed: closed))
    }

    private static func start(_ want: Time, _ length: Time, before i: Int, among others: [Clip], closed: Bool) -> Time {
        let from = i > 0 ? others[i - 1].end : .zero
        guard !closed else { return from }
        return Time.max(from, i < others.count ? Time.min(want, others[i].start - length) : want)
    }

    // MARK: clips already on the timeline

    /// What a move does.
    public struct Move: Sendable {
        /// Empty: nothing changes.
        public var commands: [any EditorCommand] = []
        /// Why they cannot go there.
        public var why: String?
        /// Clips of the main track that lay apart end up side by side.
        public var closesUp = false
    }

    /// The commands that move `id`, and with it the other `held` clips. Clips
    /// on its track go to `lane` with it, the others stay on theirs, and all
    /// keep their distance to it.
    ///
    /// Making room, each picks its own side of what it lands on. On the main
    /// track clips change places instead: they go side by side, the track
    /// closes behind them, and where the order stays as it is nothing moves.
    public static func move(_ id: EntityID, held: Set<EntityID>, to start: Time, mouse: Time, lane: Lane, _ way: Way, ids new: IDs, in p: Project) -> Move {
        guard let (own, ci) = try? p.locate(clip: id) else { return Move() }
        let from = p.tracks[own], c = from.clips[ci]
        var q = p, out: [any EditorCommand] = [], target = from.id
        switch lane {
        case .locked: return Move()
        case .new(let kind):
            target = new.track(kind)
            out.append(AddTrack(kind: kind, id: target))
            q.tracks.append(Track(id: target, kind: kind, name: ""))
        case .track(let t): target = t
        }
        // None of them goes before 0 s.
        let first = p.tracks.lazy.flatMap(\.clips).filter { held.contains($0.id) }.map(\.start).min() ?? c.start
        let start = Time.max(start, c.start - first)
        if way.mode == .overwrite {
            let along = held.subtracting([id]).sorted()
            return Move(commands: out + [signed(MoveClip(id: id, start: start, track: target == from.id ? nil : target, mode: .overwrite, along: along.isEmpty ? nil : along, ripple: false), new)])
        }
        guard way.exact else {
            var done = shift(id, held, by: start - c.start, mouse: mouse, from: from.id, to: target, new, in: q)
            if !done.commands.isEmpty { done.commands = out + done.commands }
            return done
        }

        // Cutting in: the held clip goes in at the mouse, on the main track
        // with the others from there right behind it. Then the rest follows.
        let main = q.tracks.first { $0.id == target }?.kind == .main
        let block = main ? from.clips.filter { held.contains($0.id) } : [c]
        // A main track closes first, and what is under the mouse with it.
        let shut = from.kind == .main && main ? block.reduce(Time.zero) { $0 + Time.min($1.duration, Time.max(.zero, start - $1.start)) } : .zero
        var at = start - shut, starts: [Time] = []
        for b in block { starts.append(at); at = at + b.duration }
        let cut = signed(MoveClip(id: block[0].id, start: starts[0], track: target == from.id ? nil : target, mode: .insert,
                                  along: block.count > 1 ? block.dropFirst().map(\.id) : nil, starts: block.count > 1 ? Array(starts.dropFirst()) : nil, ripple: from.kind == .main), new)
        do { try cut.apply(to: &q) } catch { return Move(why: "They do not go together there") }
        out.append(cut)
        let rest = held.subtracting(block.map(\.id)), now = block.firstIndex { $0.id == id }.map { starts[$0] } ?? start
        if !rest.isEmpty {
            let after = shift(nil, rest, by: now - c.start, mouse: mouse, from: from.id, to: target, new, fixed: Set(block.map(\.id)), in: q)
            if let why = after.why { return Move(why: why) }
            out += after.commands
        }
        return Move(commands: out, closesUp: Self.apart(block))
    }

    private static func signed(_ m: MoveClip, _ new: IDs) -> MoveClip {
        var m = m
        m.idSeed = new.seed
        return m
    }

    static func apart(_ block: [Clip]) -> Bool { zip(block, block.dropFirst()).contains { $0.end != $1.start } }

    /// Moves `held` by the same time and makes room for each. `id` is the one
    /// under the mouse, nil when it is already in place with the other `fixed`
    /// ones, which nothing here may move.
    /// `copies` are put down beside everything there is instead of moved.
    static func shift(_ id: EntityID?, _ held: Set<EntityID>, by wanted: Time, mouse: Time, from: EntityID, to target: EntityID, _ new: IDs,
                      fixed: Set<EntityID> = [], copies: [CopiedClip]? = nil, in p: Project) -> Move {
        /// A held clip, the track it is on and the one it goes to.
        var arrivals: [(clip: Clip, from: Int, to: Int)] = [], others = p.tracks.map(\.clips)
        guard let goal = p.tracks.firstIndex(where: { $0.id == target }) else { return Move() }
        for (i, t) in p.tracks.enumerated() {
            for c in t.clips where held.contains(c.id) { arrivals.append((c, i, t.id == from ? goal : i)) }
            others[i].removeAll { held.contains($0.id) }
        }
        for k in copies ?? [] {
            guard let to = k.track == from ? goal : p.tracks.firstIndex(where: { $0.id == k.track }) else { return Move(why: "Their track is gone") }
            arrivals.append((k.clip, to, to))
        }
        arrivals.sort { ($0.clip.start, $0.from) < ($1.clip.start, $1.from) }
        var by = wanted, places: [EntityID: Time] = [:], closesUp = false
        // A copy leaves no gap behind.
        var ripple = copies == nil && arrivals.contains { p.tracks[$0.from].kind == .main }

        // The main track first: where its clips can go decides how far the others move.
        if let m = p.tracks.firstIndex(where: { $0.kind == .main }), let lead = arrivals.first(where: { $0.to == m && $0.clip.id == id }) ?? arrivals.first(where: { $0.to == m }) {
            let block = arrivals.filter { $0.to == m }, was = p.tracks[m].clips, c = lead.clip
            let there = c.id == id ? mouse : c.start + by + Time(ticks: c.duration.ticks / 2)
            let i = room(c.start + by, c.duration, mouse: there, among: others[m], closed: true).index
            let stays = copies == nil && lead.from == m && c.start <= there && there < c.end
            let order = others[m][..<i].map(\.id) + block.map(\.clip.id) + others[m][i...].map(\.id)
            var at = start(.zero, .zero, before: i, among: others[m], closed: true)
            if stays || order == was.map(\.id) {
                // Put back: nothing moves, the clips that came along neither.
                // Only a clip held over the gap before it goes to its front.
                guard !stays, block.count == 1, at <= there, there < c.start, at < c.start else { return Move() }
                ripple = false
            } else {
                others[m] = closing(was, held)
                at = start(.zero, .zero, before: i, among: others[m], closed: true)
            }
            for b in block { places[b.clip.id] = at; at = at + b.clip.duration }
            closesUp = apart(block.map(\.clip))
            if id != nil { by = places[c.id]! - c.start }
        } else if ripple, let m = p.tracks.firstIndex(where: { $0.kind == .main }) {
            others[m] = closing(p.tracks[m].clips, held)
        }

        // Then the held clip, and the rest one by one around it.
        let rest = arrivals.filter { places[$0.clip.id] == nil }
        var pinned = fixed
        for a in rest.filter({ $0.clip.id == id }) + rest.filter({ $0.clip.id != id }) {
            let want = a.clip.start + by, middle = want + Time(ticks: a.clip.duration.ticks / 2)
            guard want >= .zero else { return Move(why: "\((try? p.asset(a.clip.asset).name) ?? "A clip") would start before 0 s") }
            var c = a.clip
            c.start = fit(c, want, mouse: c.id == id && places.isEmpty ? mouse : middle, in: others[a.to], pinned)
            if c.id == id { by = c.start - a.clip.start }
            places[c.id] = c.start
            pinned.insert(c.id)
            var t = Track(id: "", kind: .overlay, name: "")
            t.clips = others[a.to]
            t.push([c])
            others[a.to] = t.clips
        }

        if copies != nil {
            let put = arrivals.map { a in
                var c = a.clip
                c.start = places[c.id]!
                return CopiedClip(track: p.tracks[a.to].id, clip: c)
            }
            return Move(commands: put.isEmpty ? [] : [pasted(put, .push, new)], closesUp: closesUp)
        }

        guard let head = arrivals.first(where: { $0.clip.id == id }) ?? arrivals.first(where: { $0.from != $0.to }) ?? arrivals.first else { return Move() }
        let along = arrivals.map(\.clip.id).filter { $0 != head.clip.id }
        if arrivals.allSatisfy({ $0.from == $0.to && places[$0.clip.id] == $0.clip.start }) { return Move() }
        let m = MoveClip(id: head.clip.id, start: places[head.clip.id]!, track: head.from == head.to ? nil : target, mode: .push,
                         along: along.isEmpty ? nil : along, starts: along.isEmpty ? nil : along.map { places[$0]! }, ripple: ripple)
        return Move(commands: [signed(m, new)], closesUp: closesUp)
    }

    /// The main track without the held clips, closed up behind them.
    private static func closing(_ clips: [Clip], _ held: Set<EntityID>) -> [Clip] {
        var t = Track(id: "", kind: .main, name: "")
        t.clips = clips
        t.remove(held, ripple: true)
        return t.clips
    }

    /// The start for `c` on the nearer side of what it lands on; if that would
    /// push a `pinned` clip, on the next side that does not.
    private static func fit(_ c: Clip, _ want: Time, mouse: Time, in clips: [Clip], _ pinned: Set<EntityID>) -> Time {
        let near = room(want, c.duration, mouse: mouse, among: clips, closed: false)
        guard !pinned.isEmpty else { return near.start }
        let sides = (0...clips.count).map { i in (i, start(want, c.duration, before: i, among: clips, closed: false)) }
            .sorted { ($0.0 == near.index ? 0 : 1, abs(($0.1 - want).ticks)) < ($1.0 == near.index ? 0 : 1, abs(($1.1 - want).ticks)) }
        return sides.first { _, at in
            var t = Track(id: "", kind: .overlay, name: ""), k = c
            t.clips = clips
            k.start = at
            t.push([k])
            return zip(clips.filter { pinned.contains($0.id) }, t.clips.filter { pinned.contains($0.id) }).allSatisfy { $0.start == $1.start }
        }?.1 ?? (clips.last?.end ?? .zero)
    }

    // MARK: files and layers from outside

    /// Something new for the timeline, with the id its clip gets.
    public struct Item: Sendable {
        public var asset: MediaAsset
        public var clip: EntityID
        public var range: TimeRange?

        public init(_ asset: MediaAsset, clip: EntityID = .random("clip"), range: TimeRange? = nil) {
            (self.asset, self.clip, self.range) = (asset, clip, range)
        }

        public func length(in p: Project) -> Time {
            range?.duration.snapped(to: p.settings.frameRate) ?? p.usualLength(of: asset)
        }
        public var sound: Bool { asset.info.video == nil }
        /// It lies over the film: a title, a still.
        public var over: Bool { asset.isImage || asset.layer != nil }
    }

    /// The commands that put new clips on their tracks from `start` on:
    /// pictures one after another, and sounds one after another under them.
    /// Empty when a track is locked. `lane` picks the track for each of the two.
    public static func add(_ items: [Item], at start: Time, mouse: Time, _ way: Way, ids new: IDs, in p: Project, lane: (_ sound: Bool) -> Lane) -> [any EditorCommand] {
        var out: [any EditorCommand] = []
        for sound in [false, true] {
            let some = items.filter { $0.sound == sound }
            guard !some.isEmpty else { continue }
            var at = start.snapped(to: p.settings.frameRate), mode: PlacementMode = way.mode == .overwrite ? .overwrite : .push
            let track: EntityID, length = some.reduce(Time.zero) { $0 + $1.length(in: p) }
            switch lane(sound) {
            case .locked: return []
            case .new(let kind):
                track = new.track(kind)
                out.append(AddTrack(kind: kind, id: track))
            case .track(let id):
                track = id
                if way.mode == .overwrite { break }
                if way.exact { mode = .insert } else if let t = p.tracks.first(where: { $0.id == id }) {
                    at = room(at, length, mouse: mouse, among: t.clips, closed: t.kind == .main).start
                }
            }
            for (i, item) in some.enumerated() {
                var c = AddClip(track: track, asset: item.asset.id, start: at, sourceStart: item.range?.start, sourceDuration: item.range?.duration, mode: mode, id: item.clip)
                c.idSeed = new.seed + (sound ? "s" : "p") + "\(i)"
                out.append(c)
                at = at + item.length(in: p)
            }
        }
        return out
    }

    /// The commands that put new clips at the playhead, as from the library:
    /// footage between the clips of the main track (or from `footageAt` on),
    /// everything else on a track that is free at that moment, else on a new one.
    public static func addAtPlayhead(_ items: [Item], _ playhead: Time, _ mode: Mode, footageAt: Time? = nil, ids new: IDs, in p: Project) -> [any EditorCommand] {
        let cut = footageAt ?? playhead
        let footage = items.filter { !$0.sound && !$0.over }, rest = items.filter { i in !footage.contains { $0.clip == i.clip } }
        let main = p.tracks.first { $0.kind == .main && !$0.locked }
        var out = add(main == nil ? [] : footage, at: cut, mouse: cut, Way(mode), ids: new, in: p) { _ in .track(main!.id) }
        out += add(main == nil ? items : rest, at: playhead, mouse: playhead, Way(.overwrite), ids: new, in: p) { sound in
            let all = (main == nil ? items : rest).filter { $0.sound == sound }.reduce(Time.zero) { $0 + $1.length(in: p) }
            let kind: TrackKind = sound ? .audio : .overlay
            return p.tracks.first { $0.kind == kind && !$0.locked && $0.overlapping(TimeRange(start: playhead, duration: all)).isEmpty }.map { .track($0.id) } ?? .new(kind)
        }
        return out
    }

    // MARK: what it costs

    /// A part of a clip that is covered and will be gone.
    public struct Loss: Equatable, Sendable {
        public var track: EntityID
        /// The clip, cut to the part that goes.
        public var part: Clip
        /// Nothing of it stays.
        public var whole: Bool
    }

    /// What the clips in `held` cut away in `after`, of what was there `before`.
    public static func losses(_ held: Set<EntityID>, _ before: Project, _ after: Project) -> [Loss] {
        after.tracks.flatMap { t -> [Loss] in
            guard let was = before.tracks.first(where: { $0.id == t.id }) else { return [] }
            let over = t.clips.filter { held.contains($0.id) }.map { c in (c.range, was.overlapping(c.range, ignoring: held)) }
            var gone: [EntityID: Int64] = [:], out: [Loss] = []
            for (r, clips) in over {
                for c in clips {
                    var part = c
                    part.start = Time.max(c.start, r.start)
                    part.duration = Time.min(c.end, r.end) - part.start
                    part.sourceStart = c.sourceStart + Time(ticks: Int64(Double((part.start - c.start).ticks) * c.speed))
                    part.sourceDuration = Time(ticks: Int64(Double(part.duration.ticks) * c.speed))
                    gone[c.id, default: 0] += part.duration.ticks
                    out.append(Loss(track: t.id, part: part, whole: false))
                }
            }
            for i in out.indices { out[i].whole = was.clips.contains { $0.id == out[i].part.id && gone[$0.id] == $0.duration.ticks } }
            return out
        }
    }

    /// The same in words: "Cuts Interview", "Replaces 2 clips".
    public static func words(_ losses: [Loss], in p: Project) -> String {
        func say(_ verb: String, _ whole: Bool) -> String? {
            var seen = Set<EntityID>()
            let clips = losses.filter { $0.whole == whole && seen.insert($0.part.id).inserted }
            guard let c = clips.first?.part else { return nil }
            return clips.count == 1 ? "\(verb) \(name(c, in: p))" : "\(verb) \(clips.count) clips"
        }
        let all = [say("Replaces", true), say("Cuts", false)].compactMap { $0 }
        return all.count == 2 ? all[0] + ", cuts" + all[1].dropFirst(4) : all.first ?? ""
    }

    /// What going in exactly at the mouse does to the others: the clip that is
    /// split, and how far everything after it moves.
    public static func words(cuttingIn held: Set<EntityID>, at t: Time, on track: EntityID, _ before: Project, _ after: Project) -> String {
        guard let was = before.tracks.first(where: { $0.id == track }), let now = after.tracks.first(where: { $0.id == track }) else { return "" }
        let known = Set(was.clips.map(\.id))
        let split = now.clips.contains { !known.contains($0.id) && !held.contains($0.id) } ? now.clips.last { $0.end <= t && !held.contains($0.id) } : nil
        let moved = now.clips.lazy.filter { !held.contains($0.id) && $0.start >= t }.compactMap { c in was.clips.first { $0.id == c.id }.map { c.start - $0.start } }.first { $0 != .zero }
        let tail = split != nil || moved.map { $0 > .zero } == true ? "everything after it moves" : ""
        guard let split else { return tail.capitalizedFirst }
        return "Splits \(name(split, in: before)), \(tail)"
    }

    /// A clip as a person calls it.
    public static func name(_ c: Clip, in p: Project) -> String {
        guard let a = try? p.asset(c.asset) else { return "a clip" }
        return a.layer == nil && !a.isHyperFrames ? a.name.withoutExtension : a.name
    }

    // MARK: snapping

    /// Where something held at `want` starts when it catches on one of
    /// `points`, and the point it caught on: with its start or, `length` later,
    /// with its end, whichever is closer. Already being there counts as caught.
    /// Without a length only the start catches.
    public static func snap(_ want: Time, _ length: Time?, to points: [Time], within reach: Time) -> (start: Time, caught: Time?) {
        var best = (start: Time.max(.zero, want), caught: Time?.none), distance = reach.ticks + 1
        for p in points where abs((p - want).ticks) < distance { (best, distance) = ((p, p), abs((p - want).ticks)) }
        guard let length else { return best }
        for p in points where p >= length && abs((p - want - length).ticks) < distance { (best, distance) = ((p - length, p), abs((p - want - length).ticks)) }
        return best
    }
}

extension String {
    /// "beach.mov" as a person calls it.
    var withoutExtension: String { lastIndex(of: ".").map { $0 == startIndex ? self : String(self[..<$0]) } ?? self }
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

extension Project {
    /// How long a whole file is on the timeline, in whole frames.
    public func usualLength(of a: MediaAsset) -> Time {
        (a.isImage ? Time(seconds: MediaAsset.stillDefaultSeconds) : a.info.duration).snapped(to: settings.frameRate)
    }
}
