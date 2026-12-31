import AppKit
import EditorCore
import EditorKit
import UniformTypeIdentifiers

/// What is being dragged in from the library or Finder. Files of the library
/// are known at once. New ones are read in the background; until then each is
/// drawn as a clip of 3 s.
@MainActor
final class Incoming {
    let number: Int
    private(set) var items: [Landing.Item] = []
    /// Those not in the library yet; they are added in the same step as their clips.
    private(set) var new = Set<EntityID>()
    private(set) var unreadable: [String] = []
    /// Reads the new files.
    private(set) var reading: Task<Void, Never>?
    /// When the mouse came over the top of the tracks, on its way in.
    var above: CFTimeInterval?
    /// The mouse has been on a track: over the top now means a new one.
    var inside = false

    static let guess = Time(seconds: 3)

    init(number: Int, urls: [URL], layers: [EntityID], in p: Project, prober: any MediaProber, changed: @escaping @MainActor () -> Void) {
        self.number = number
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
        guard !new.isEmpty else { return }
        let files = items.map(\.asset).filter { new.contains($0.id) }
        reading = Task { [weak self] in
            for a in files {
                let url = URL(fileURLWithPath: a.path)
                let info = try? await prober.probe(url), print = try? Editor.fingerprint(url)
                guard let self, !Task.isCancelled else { return }
                if let info, let print {
                    learn(a.id, info, print)
                } else {
                    items.removeAll { $0.asset.id == a.id }
                    new.remove(a.id)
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
        items[i].asset.kind = info.video?.codec.hasPrefix("image/") == true ? .image : .file
    }

    /// What a file looks like from its name alone.
    private static func guessed(_ u: URL) -> MediaAsset? {
        let type = UTType(filenameExtension: u.pathExtension)
        if u.hasDirectoryPath || type?.conforms(to: .text) == true { return nil }
        let sound = type?.conforms(to: .audio) == true, image = type?.conforms(to: .image) == true
        let info = MediaInfo(duration: image ? MediaAsset.stillDuration : guess,
                             video: sound ? nil : VideoInfo(width: 1920, height: 1080, frameRate: image ? 0 : 30, codec: image ? "image/\(u.pathExtension)" : "unknown"),
                             audio: sound ? AudioInfo(sampleRate: 48000, channels: 2, codec: "unknown") : nil)
        return MediaAsset(id: .random("media"), path: u.path, name: u.lastPathComponent, fingerprint: "", info: info, kind: image ? .image : .file)
    }

    /// The commands that bring in what is new and place all of it.
    func commands(_ place: ([Landing.Item]) -> [any EditorCommand]) -> [any EditorCommand] {
        let added = items.map(\.asset).filter { new.contains($0.id) }, placed = place(items)
        return placed.isEmpty ? [] : (added.isEmpty ? [] : [AddMedia(assets: added)]) + placed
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
        let board = sender.draggingPasteboard
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let layers = (board.pasteboardItems ?? []).compactMap { $0.string(forType: MediaPoolPanel.layerType) }.map { EntityID($0) }
        guard !urls.isEmpty || !layers.isEmpty else { return [] }
        endDrag()
        beginDrag()
        drop = Incoming(number: sender.draggingSequenceNumber, urls: urls, layers: layers, in: project, prober: owner.runtime.editor.prober) { [weak self] in self?.dropLearned() }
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

    private func cancelDrop() {
        guard let drop else { return }
        drop.reading?.cancel()
        self.drop = nil
        endDrag()
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { drop != nil }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        _ = draggingUpdated(sender)
        guard let drop, let owner else { return false }
        guard plan?.commands.isEmpty == false else {
            cancelDrop()
            return false
        }
        let at = dropPoint(), count = dragCount
        self.drop = nil
        // The result stays on screen until the project has it.
        if var p = plan { p.hand = []; show(p, glides: true) }
        Task {
            await drop.reading?.value
            // Made again from what the files turned out to be and the project as it is now.
            if let p = project, let done = applied(drop.commands { at.commands($0, p) }, to: p), !done.commands.isEmpty {
                await owner.perform(done.commands)
                select(drop.items.map(\.clip).filter { c in project?.tracks.contains { $0.clips.contains { $0.id == c } } == true })
            }
            owner.cannotRead(drop.unreadable)
            if dragCount == count { endDrag() }
        }
        return true
    }

    /// A file has been read: its clip gets its real length and picture.
    private func dropLearned() {
        findFilms()
        guard drop != nil else { return }
        followMouse()
    }

    /// Where the mouse holds the files, kept to work it out again when they are read.
    struct DropPoint {
        var want: Time, mouse: Time, place: Landing.Place, way: Landing.Way, ids: Landing.IDs
        /// The edge of the first clip the drop is held by, when its end caught on something.
        var start: Time

        func commands(_ items: [Landing.Item], _ p: Project) -> [any EditorCommand] {
            Landing.add(items, at: start, mouse: mouse, way, ids: ids, in: p) { sound in Landing.lane(sound: sound, at: place, in: p) }
        }
    }

    private func dropPoint() -> DropPoint {
        let want = Time.max(.zero, freeTime(atX: dragPoint.x)), length = drop?.items.first.flatMap { i in project?.usualLength(of: i.asset) } ?? .zero
        return DropPoint(want: want, mouse: want, place: dropPlace(), way: way, ids: ids, start: snappedStart(want, length, excluding: []).0)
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
        guard let drop, let first = drop.items.first else {
            var out = Plan(project: p, clips: [])
            out.limited = true
            out.label = drop?.unreadable.count == 1 ? "This file cannot be read as video, sound or a picture" : "These files cannot be read as video, sound or pictures"
            return out
        }
        let at = dropPoint(), length = p.usualLength(of: first.asset), clips = Set(drop.items.map(\.clip))
        // The files as they are held, for a place that does not take them where the mouse is.
        func hand(_ track: EntityID, in q: Project) -> [Held] {
            var start = at.want
            return drop.items.filter { $0.sound == first.sound }.map { i in
                let d = q.usualLength(of: i.asset)
                defer { start = start + d }
                return Held(clip: Clip(id: i.clip, asset: i.asset.id, start: start, duration: d, sourceStart: .zero, sourceDuration: d), track: track)
            }
        }
        for sound in Set(drop.items.map(\.sound)) {
            guard case .locked(let t) = Landing.lane(sound: sound, at: at.place, in: p) else { continue }
            var q = p
            q.media += drop.items.map(\.asset).filter { drop.new.contains($0.id) }
            var out = Plan(project: q, clips: clips)
            out.hand = hand(t, in: q)
            out.refused = t
            out.label = "Track is locked"
            return out
        }
        guard let done = applied(drop.commands { at.commands($0, p) }, to: p), let (t, k) = try? done.project.locate(clip: first.clip) else { return Plan(project: p, clips: []) }
        var out = Plan(project: done.project, clips: clips)
        out.commands = done.commands
        let landed = done.project.tracks[t].clips[k]
        finish(&out, Landing.lane(sound: first.sound, at: at.place, in: p), landed, want: at.want, start: at.start,
               caught: snappedStart(at.want, length, excluding: []).1, count: drop.items.count)
        if CGFloat(abs((at.want - landed.start).seconds)) * pps > snapDistance + 1 { out.hand = hand(done.project.tracks[t].id, in: done.project) }
        return out
    }
}
