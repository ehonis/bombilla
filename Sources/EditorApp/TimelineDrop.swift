import AppKit
import EditorCore
import EditorKit
import UniformTypeIdentifiers

/// What is being dragged in from the library or Finder. Files of the library
/// are known at once. New ones are read in the background; until then each is
/// drawn as a clip of 3 s.
@MainActor
final class Incoming {
    private(set) var items: [Landing.Item] = []
    /// Those not in the library yet; they are added in the same step as their clips.
    private(set) var new = Set<EntityID>()
    /// Those whose length is still a guess.
    private(set) var unread = Set<EntityID>()
    private(set) var unreadable: [String] = []
    /// Reads the new files.
    private(set) var reading: Task<Void, Never>?
    /// When the mouse came over the top of the tracks, on its way in.
    var above: CFTimeInterval?
    /// The mouse has been on a track: over the top now means a new one.
    var inside = false

    static let guess = Time(seconds: 3)

    convenience init(_ drop: MediaPoolPanel.Drop, in p: Project, prober: any MediaProber, changed: @escaping @MainActor () -> Void) {
        switch drop {
        case .library(let assets): self.init(library: assets)
        case .files(let urls, let layers): self.init(urls: urls, layers: layers, in: p, prober: prober, changed: changed)
        }
    }

    /// How many takes its card has, and which of them this is.
    private(set) var takes = 0, take = 1
    private var attachment: AttachToCard?

    /// Someone removed the shot while its card was held.
    func isGone(from p: Project) -> Bool { attachment.map { a in !p.plan.contains { $0.id == a.card } } ?? false }
    static let gone = "This shot was removed"

    init(take: Landing.Item, card: EntityID, number: Int, count: Int) {
        items = [take]
        (self.take, takes) = (number, count)
        attachment = AttachToCard(card: card, clips: [take.clip])
    }

    init(library: [MediaAsset]) {
        items = library.map { .init($0, range: $0.marks) }
    }

    init(urls: [URL], layers: [EntityID], in p: Project, prober: any MediaProber, changed: @escaping @MainActor () -> Void) {
        for u in urls.map(\.standardizedFileURL) {
            if let a = p.media.first(where: { $0.layer == nil && $0.path == u.path }) {
                if !a.isHyperFrames { items.append(.init(a)) }
            } else if let a = Self.guessed(u) {
                items.append(.init(a))
                new.insert(a.id)
            } else {
                unreadable.append(u.lastPathComponent)
            }
        }
        items += layers.compactMap { try? p.asset($0) }.map { .init($0) }
        unread = new
        guard !new.isEmpty else { return }
        let files = items.map(\.asset).filter { new.contains($0.id) }
        reading = Task { [weak self] in
            for a in files {
                let url = URL(fileURLWithPath: a.path)
                let info = try? await prober.probe(url), print = try? await MediaReads.files.run { try Editor.fingerprint(url) }
                guard let self, !Task.isCancelled else { return }
                if let info, let print {
                    learn(a.id, info, print)
                } else {
                    items.removeAll { $0.asset.id == a.id }
                    new.remove(a.id)
                    unread.remove(a.id)
                    unreadable.append(a.name)
                }
                changed()
            }
        }
    }

    private func learn(_ id: EntityID, _ info: MediaInfo, _ fingerprint: String) {
        guard let i = items.firstIndex(where: { $0.asset.id == id }) else { return }
        items[i].asset.info = info
        items[i].asset.fingerprint = fingerprint
        unread.remove(id)
        items[i].asset.kind = info.video?.codec.hasPrefix("image/") == true ? .image : .file
    }

    enum Looks { case right, wrong, unknown }

    /// Whether a file is footage, as far as its name and the library tell. No disk is asked, as the
    /// mouse is still moving.
    static func looks(_ u: URL, in p: Project) -> Looks {
        if let known = p.media.first(where: { $0.layer == nil && $0.path == u.path }) { return known.isHyperFrames ? .wrong : .right }
        if isNoFootage(u) { return .wrong }
        guard let type = UTType(filenameExtension: u.pathExtension) else { return .unknown }
        return type.conforms(to: .audiovisualContent) || type.conforms(to: .image) ? .right : .unknown
    }

    /// A folder or a text is turned away by its name.
    private static func isNoFootage(_ u: URL) -> Bool {
        u.hasDirectoryPath || UTType(filenameExtension: u.pathExtension)?.conforms(to: .text) == true
    }

    /// What a file looks like from its name alone.
    private static func guessed(_ u: URL) -> MediaAsset? {
        let type = UTType(filenameExtension: u.pathExtension)
        if isNoFootage(u) { return nil }
        let sound = type?.conforms(to: .audio) == true, image = type?.conforms(to: .image) == true
        let info = MediaInfo(duration: image ? MediaAsset.stillDuration : guess,
                             video: sound ? nil : VideoInfo(width: 1920, height: 1080, frameRate: image ? 0 : 30, codec: image ? "image/\(u.pathExtension)" : "unknown"),
                             audio: sound ? AudioInfo(sampleRate: 48000, channels: 2, codec: "unknown") : nil)
        return MediaAsset(id: .random("media"), path: u.path, name: u.lastPathComponent, fingerprint: "", info: info, kind: image ? .image : .file)
    }

    /// What can be placed in `p`, and what of it goes into the library first.
    /// A file that got there meanwhile, or came twice, is used from there.
    func ready(in p: Project) -> (items: [Landing.Item], added: [MediaAsset]) {
        var known: [String: MediaAsset] = [:], added: [MediaAsset] = [], out: [Landing.Item] = []
        for a in p.media where a.layer == nil && known[a.path] == nil { known[a.path] = a }
        for i in items where i.length(in: p) > .zero {
            if !new.contains(i.asset.id) {
                if p.media.contains(where: { $0.id == i.asset.id }) { out.append(i) }
            } else if let a = known[i.asset.path] {
                out.append(.init(a, clip: i.clip))
            } else {
                known[i.asset.path] = i.asset
                added.append(i.asset)
                out.append(i)
            }
        }
        return (out, added)
    }

    /// The commands that bring in what is new and place all of it.
    func commands(in p: Project, _ place: ([Landing.Item]) throws -> [any EditorCommand]) rethrows -> [any EditorCommand] {
        let (items, added) = ready(in: p), placed = try place(items)
        guard !placed.isEmpty else { return [] }
        if let attachment { return placed + [attachment] }
        return (added.isEmpty ? [] : [AddMedia(assets: added)]) + placed
    }

    /// The files that are left out, and why.
    func trouble(in p: Project) -> String? {
        let short = items.filter { $0.length(in: p) <= .zero }.map(\.asset.name)
        func say(_ names: [String], _ one: String, _ many: String) -> String? {
            names.first.map { names.count == 1 ? "\($0) \(one)" : "\($0) and \(names.count - 1) more \(many)" }
        }
        let all = [say(unreadable, "cannot be read as video, sound or a picture", "cannot be read as video, sound or pictures"),
                   say(short, "is shorter than one frame", "are shorter than one frame")].compactMap { $0 }
        return all.isEmpty ? nil : all.joined(separator: "\n")
    }
}

extension TimelineView {
    /// Returns what the drag may do, whichever keys are held: files stay where they are.
    private func answer(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let plan, !plan.commands.isEmpty else { return [] }
        return [.copy, .generic, .link, .move].first { sender.draggingSourceOperationMask.contains($0) } ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let project, let owner, drag == nil else { return [] }
        guard let files = MediaPoolPanel.drop(sender.draggingPasteboard, in: project) else { return [] }
        endDrag()
        beginDrag()
        drop = Incoming(files, in: project, prober: owner.runtime.editor.prober) { [weak self] in self?.dropLearned() }
        findFilms()
        loadWaveforms()
        // The clip itself is drawn in the timeline; the picture under the mouse would hide it.
        sender.enumerateDraggingItems(options: [], for: self, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in item.imageComponentsProvider = nil }
        startTicking()
        return draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard drop != nil else { return [] }
        mouseInWindow = sender.draggingLocation
        modifiers = keysHeld()
        followMouse()
        return answer(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { cancelDrop() }

    /// Escape and drags that end elsewhere; a drop has taken `drop` by then.
    override func draggingEnded(_ sender: NSDraggingInfo) { cancelDrop() }

    func cancelDrop() {
        guard let drop else { return }
        drop.reading?.cancel()
        self.drop = nil
        endDrag()
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { drop != nil }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        _ = draggingUpdated(sender)
        return releaseDrop()
    }

    /// A file has been read: its clip gets its real length and picture.
    private func dropLearned() {
        findFilms()
        guard drop != nil else { return }
        followMouse()
    }

    /// Where the mouse holds the files, kept to work it out again when they are read.
    struct DropPoint {
        var want: Time, place: Landing.Place, way: Landing.Way, ids: Landing.IDs
        /// The mouse is over the sound tracks.
        var sound: Bool
        /// What it may catch on, within this reach; nothing while snapping is off.
        var points: [Time], reach: Time

        /// The one the drop is held by: of the kind of track under the mouse.
        func lead(_ items: [Landing.Item]) -> Landing.Item? { items.first { $0.sound == sound } ?? items.first }

        /// Where the first of them starts. An end catches only once it is known.
        func start(_ items: [Landing.Item], unread: Set<EntityID>, in p: Project) -> (start: Time, caught: Time?) {
            Landing.snap(want, lead(items).flatMap { unread.contains($0.asset.id) ? nil : $0.length(in: p) }, to: points, within: reach)
        }

        func lane(sound: Bool, _ items: [Landing.Item], in p: Project) -> Landing.Lane {
            Landing.lane(sound: sound, at: place, over: !sound && items.allSatisfy { $0.sound || $0.over }, in: p)
        }

        /// Throws when they can't go there, and why.
        func commands(_ items: [Landing.Item], unread: Set<EntityID>, in p: Project) throws -> [any EditorCommand] {
            let m = Landing.add(items, at: start(items, unread: unread, in: p).start, mouse: want, way, ids: ids, in: p) { lane(sound: $0, items, in: p) }
            if let why = m.why { throw EditorError.invalid(why) }
            return m.commands
        }
    }

    func dropPoint() -> DropPoint {
        let place = dropPlace()
        let sound = switch place { case .above: false; case .below: true; case .track(let id): rows.first { $0.track.id == id }?.track.kind == .audio }
        return DropPoint(want: Time.max(.zero, freeTime(atX: dragPoint.x)), place: place, way: way, ids: ids, sound: sound, points: snaps ? snapPoints(excluding: []) : [], reach: snapReach)
    }

    /// Coming in from the library the mouse crosses the ruler; only once it
    /// rests there, or comes back up, does it ask for a new track.
    private func dropPlace() -> Landing.Place {
        let there = place(atY: dragPoint.y)
        guard let drop, there == .above, !drop.inside, !openLanes.contains(.overlay) else {
            drop?.inside = true
            return there
        }
        let now = CACurrentMediaTime(), since = drop.above ?? now
        drop.above = since
        guard now - since < 0.3 else { return there }
        return rows.first { $0.track.kind != .audio }.map { .track($0.track.id) } ?? there
    }

    /// Works out where everything would land if the mouse were let go now.
    func dropPlan(_ p: Project) -> Plan? {
        guard let drop else { return nil }
        return dropPlan(p, drop, dropPoint())
    }

    func dropPlan(_ p: Project, _ drop: Incoming, _ at: DropPoint) -> Plan? {
        let (items, added) = drop.ready(in: p), clips = Set(items.map(\.clip))
        if drop.isGone(from: p) {
            var out = Plan(project: p, clips: [])
            (out.limited, out.label) = (true, Incoming.gone)
            return out
        }
        guard let lead = at.lead(items) else {
            var out = Plan(project: p, clips: [])
            out.limited = true
            out.label = drop.trouble(in: p) ?? "Nothing here can be placed"
            return out
        }
        // The files at the mouse, small enough to see whole however close the timeline is.
        func hand(on track: EntityID, in q: Project) -> [Held] {
            var start = at.want, room: CGFloat = 180, out: [Held] = []
            for i in items where i.sound == lead.sound && room > 12 {
                let d = i.length(in: q), w = min(room, CGFloat(d.seconds) * pps)
                out.append(Held(clip: Clip(id: i.clip, asset: i.asset.id, start: start, duration: d, sourceStart: i.range?.start ?? .zero, sourceDuration: i.range?.duration ?? d), track: track, width: w))
                start = start + d
                room -= w
            }
            return out
        }
        /// Held at the mouse, and not to be put down there.
        func refused(_ why: String, on t: EntityID) -> Plan {
            var q = p
            q.media += added
            var out = Plan(project: q, clips: clips, lifted: true)
            out.hand = hand(on: t, in: q)
            (out.label, out.limited) = (why, true)
            return out
        }
        for sound in Set(items.map(\.sound)) {
            guard case .locked(let t) = at.lane(sound: sound, items, in: p) else { continue }
            var out = refused("Track is locked", on: t)
            (out.refused, out.limited) = (t, false)
            return out
        }
        let commands: [any EditorCommand]
        do { commands = try drop.commands(in: p) { try at.commands($0, unread: drop.unread, in: p) } } catch {
            let here: EntityID? = if case .track(let t) = at.lane(sound: lead.sound, items, in: p) { t } else { p.tracks.first { $0.kind == (lead.sound ? .audio : .main) }?.id }
            return refused((error as? EditorError)?.message ?? "\(error)", on: here ?? "")
        }
        guard let done = applied(commands, to: p), let (t, k) = try? done.project.locate(clip: lead.clip) else {
            guard let why = refusal(commands, in: p), case .track(let t) = at.lane(sound: lead.sound, items, in: p) else { return Plan(project: p, clips: []) }
            return refused(why, on: t)
        }
        var out = Plan(project: done.project, clips: clips, lifted: true)
        out.commands = done.commands
        let track = done.project.tracks[t], landed = track.clips[k], (start, caught) = at.start(items, unread: drop.unread, in: p)
        if landed.start == start { out.snappedTo = caught }
        let same = items.filter { $0.sound == lead.sound }
        var words = [same.count > 1 ? "\(same.count) clips" : String(format: "%.2f s", landed.duration.seconds)]
        if !drop.unread.isEmpty { words[0] = "Reading length…" }
        if drop.takes > 1 { words.append("Take \(drop.take) of \(drop.takes), Tab for the next") }
        // Pictures and sounds land on tracks of their own: say where the others go.
        if let other = items.first(where: { $0.sound != lead.sound }), let (a, b) = try? done.project.locate(clip: other.clip) {
            let to = done.project.tracks[a]
            words.insert("On \(track.name)", at: 0)
            words.append("\(other.sound ? "Sound" : "Picture") at \(MainWindowController.format(to.clips[b].start)) on \(to.name.isEmpty ? "a new track" : to.name)")
        }
        if items.count < drop.items.count { words.append("\(drop.items.count - items.count) left out") }
        tell(&out, p, lead.clip, words, using: at.way)
        if isFar(at.want, from: landed.start) { out.hand = hand(on: track.id, in: done.project) }
        return out
    }
}
