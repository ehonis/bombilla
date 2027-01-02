import AppKit
import EditorCore
import EditorKit

/// What ⌘C took: whole clips, so they can be pasted after the originals are
/// gone and in another version of the film.
struct Clipboard {
    /// The project they are from: its media is not in another one.
    var project: EntityID
    var clips: [CopiedClip]
    /// What their tracks were, for one that is gone when they are pasted.
    var kinds: [EntityID: TrackKind]
    /// The looks they wear, and the version they wore them in.
    var looks: [Look]
    var version: EntityID?

    init(_ ids: Set<EntityID>, in p: Project) {
        (project, version) = (p.id, p.version)
        clips = p.copied(ids)
        kinds = Dictionary(uniqueKeysWithValues: p.tracks.map { ($0.id, $0.kind) })
        let worn = Set(clips.compactMap(\.clip.look))
        looks = p.looks.filter { worn.contains($0.id) }
    }
}

/// A paste, or footage added to the film, that took the playhead along. Undoing it takes
/// the playhead back, so the next one goes where that one was; redoing it goes on again.
struct Pasted {
    /// What its command made its ids from. Its clips do not tell it apart: another
    /// paste may bring one of them back under the id it had.
    var seed: String
    var from: Time, to: Time
}

extension HistoryRecord {
    /// Whether `paste` came in with it. A clip that was added has the seed of its step
    /// and its own number behind it (`Landing.add`).
    func brought(_ paste: Pasted) -> Bool {
        (commands ?? []).contains {
            guard let seed = $0.args["idSeed"]?.stringValue else { return false }
            return switch $0.name {
            case PasteClips.name, AddShotsToCut.name: seed == paste.seed
            case AddClip.name: seed.hasPrefix(paste.seed + "p")
            default: false
            }
        }
    }
}

extension MainWindowController {
    /// The clips ⌘V would paste, by the ids they had.
    var copiedClips: [EntityID] { clipboard?.clips.map(\.clip.id) ?? [] }

    /// Cut, copy, paste, duplicate, split and the blade, as the person has them.
    func editTools() -> [Tool] {
        let w = AppBox(value: self)
        return [
            Tool("ui.copy", .manage, "Copy whole clips for ui.paste (⌘C): the selected ones, or the given ones. They can be pasted after the originals are deleted and in another version of the project. Returns them as clip.paste takes them.", [
                Parameter("ids", .array(.id), "Clip ids; default the selection"),
            ]) { _, args in
                let ids = (try args.strings("ids")).map { Set($0.map { EntityID($0) }) }
                return try await MainActor.run {
                    try w.value.copyClips(ids)
                    let c = w.value.clipboard
                    return try .object(["copied": .array(w.value.copiedClips.map { .string($0.raw) }), "clips": JSONValue(encoding: c?.clips ?? []), "looks": JSONValue(encoding: c?.looks ?? [])])
                }
            },
            Tool("ui.paste", .write, "Paste what was copied (⌘V), each clip on the track it came from, by what the switch on the timeline's bar says: others make room, or are covered. The new clips are selected and the playhead goes to their end, so the next paste follows them. A look this version has with other values stays as it is here: looksDiffer names those. For your own edits clip.paste takes clips directly.", [
                Parameter("time", .seconds, "Where the earliest of them starts, and the playhead stays; default the playhead"),
                Parameter("mode", .oneOf(Landing.Mode.allCases.map(\.rawValue)), "Default what the switch says"),
            ]) { _, args in
                let t = try args.time("time"), mode = try args.string("mode").flatMap(Landing.Mode.init)
                return try await w.value.paste(at: t, mode)
            },
            Tool("ui.duplicate", .write, "Put a copy of the selected clips, or the given ones, right behind the last of them (⌘D), and select the copies.", [
                Parameter("ids", .array(.id), "Clip ids; default the selection"),
            ]) { _, args in
                try await w.value.duplicate((try args.strings("ids")).map { Set($0.map { EntityID($0) }) })
            },
            Tool("ui.split", .write, "Cut at the playhead (⌘B): the selected clips it runs through, else the clip under it on the main track. With all (⇧⌘B), every clip it runs through on tracks that are not locked. Says so when there is nothing to cut. For your own edits use timeline.split.", [
                Parameter("time", .seconds, "Default the playhead"),
                Parameter("all", .boolean, "On all tracks; default false"),
            ]) { _, args in
                try await w.value.split(at: try args.time("time"), all: try args.bool("all") ?? false)
            },
            Tool("ui.deleteToEdge", .write, "Delete the start of a clip up to the playhead (Q), or its end from there on (W): of the selected clips under the playhead, else of the one on the main track. The main track closes up; on the others nothing else moves. For your own edits use timeline.deleteToEdge.", [
                Parameter("side", .oneOf(DeleteToClipEdge.Side.allCases.map(\.rawValue)), "left (the start) or right (the end)", required: true),
                Parameter("time", .seconds, "Default the playhead"),
            ]) { _, args in
                guard let side = try args.string("side").flatMap(DeleteToClipEdge.Side.init) else { throw EditorError.invalid("side is left or right", parameter: "side") }
                return try await w.value.deleteToEdge(side, at: try args.time("time"))
            },
            Tool("ui.tool", .manage, "What the mouse does on the timeline: select (picks clips up) or blade (cuts where it is clicked).", [
                Parameter("tool", .oneOf(HandTool.allCases.map(\.rawValue)), "select or blade; omit to switch"),
            ]) { _, args in
                let word = try args.string("tool"), tool = word.flatMap(HandTool.init)
                if word != nil, tool == nil { throw EditorError.invalid("tool is select or blade", parameter: "tool") }
                return await MainActor.run {
                    let t = w.value.timeline
                    t.tool = tool ?? (t.tool == .blade ? .select : .blade)
                    return .object(["tool": .string(t.tool.rawValue)])
                }
            },
        ]
    }

    /// Keys and buttons that the timeline does itself. Keys saved before these
    /// tools were there name the commands under them, with just these arguments.
    /// One that says more (ripple, follow, dryRun) means the command itself.
    func timelineBinding(_ tool: String, _ args: JSONValue?) -> Bool {
        let own: String, none = JSONValue.object([:])
        // What the key says, whole: with the playhead and the selection filled in.
        var given = filled(tool, args)
        func just(_ known: [String: JSONValue], _ free: String? = nil) -> Bool { args?.objectValue?.filter { $0.key != free } == known }
        switch tool {
        case "clip.nudge" where just(["ids": .string("$selection")], "frames"): (own, given) = ("ui.nudge", .object(["frames": args?["frames"] ?? .number(1)]))
        case "ui.nudge", "ui.split", "ui.deleteToEdge", "ui.paste", "ui.duplicate": own = tool
        case "timeline.split" where just(["time": .string("$playhead"), "tracks": .string("$selectedTracks")]): (own, given) = ("ui.split", none)
        case "timeline.deleteToEdge" where just(["time": .string("$playhead")], "side"):
            (own, given) = ("ui.deleteToEdge", .object(["side": args?["side"] ?? .null]))
        case "clip.copyTo" where just(["ids": .string("$copied"), "start": .string("$playhead")]): (own, given) = ("ui.paste", none)
        case "clip.duplicate" where just(["ids": .string("$selection")]): (own, given) = ("ui.duplicate", none)
        case "ui.deleteRange" where args == nil:
            cutMarked()
            return true
        case "ui.tool":
            if let e = NSApp.currentEvent, e.type == .keyDown {
                // Held down it repeats, also after Escape put the blade away.
                if e.isARepeat { return true }
                timeline.heldKey = .init(code: e.keyCode, since: ProcessInfo.processInfo.systemUptime, before: timeline.tool)
            }
            return false
        case "ui.copy" where args == nil:
            // At once: ⌘V may be right behind it.
            do { try copyClips(nil) } catch { show((error as? EditorError)?.message ?? "\(error)") }
            return true
        case "ui.copyGrade", "ui.pasteGrade": return gradeBinding(tool, given)
        default: return false
        }
        start { [self, given] in
            // What it says when nothing happens is for a person, without the tool's name.
            do { _ = try await uiTools.first { $0.name == own }?.call(runtime.editor, arguments: given) } catch {
                show(EditorError.words(of: error))
                NSSound.beep()
            }
        }
        return true
    }

    private func copyClips(_ ids: Set<EntityID>?) throws {
        guard let p = project else { throw EditorError.invalid("Open or create a project first") }
        let taken = Clipboard(ids ?? timeline.selection, in: p)
        // What was copied before stays when nothing is selected.
        guard !taken.clips.isEmpty else { throw EditorError.invalid("Select clips first") }
        clipboard = taken
    }

    /// ⌘X: copied before they go, whatever comes in between.
    func cutClips() {
        do { try copyClips(nil) } catch { return show((error as? EditorError)?.message ?? "") }
        runBinding(tool: "clip.remove", args: .object(["ids": .string("$selection")]))
    }

    private func paste(at t: Time?, _ mode: Landing.Mode?) async throws -> JSONValue {
        guard let board = clipboard else { throw EditorError.invalid("Nothing was copied yet: select clips and press ⌘C") }
        guard board.project == project?.id else { throw EditorError.invalid("These clips are from another project, and its files are not in this one") }
        return try await inTurn { [self] in
            let from = playhead, mode = mode ?? timelineSettings.landing, follows = handFollows, ids = Landing.IDs()
            let (made, aside) = try await land("Pasted") { Landing.paste(board.clips, kinds: board.kinds, at: t ?? from, mode, looks: board.looks, follows: follows, ids: ids, in: $0) }
            let ends = project?.tracks.flatMap { $0.clips.filter { made.contains($0.id) }.map(\.end) } ?? []
            if t == nil { goOn(after: made, to: ends.max(), from: from, seed: ids.seed) }
            // In the version they were copied in, a look that was changed since is no surprise.
            let differ = board.version == project?.version ? [] : project.map { Landing.changed(board.looks, in: $0) } ?? []
            let looks = differ.isEmpty ? nil : "\(differ.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))) look\(differ.count == 1 ? "s" : "") different in this version"
            say([aside, looks])
            return .object(["clips": .array(made.sorted().map { .string($0.raw) }), "looksDiffer": .array(differ.map { .string($0) })].merging(aside.map { ["note": .string($0)] } ?? [:]) { $1 })
        }
    }

    /// What comes next goes behind what was just put in: the playhead goes to its end,
    /// and undo takes it back. While it plays the playhead is the film's.
    func goOn(after made: Set<EntityID>, to end: Time?, from: Time, seed: String) {
        guard !runtime.player.isPlaying, let end else { return }
        timeline.go(to: end)
        timeline.reveal(made, upTo: end)
        pastes = pastes.suffix(99) + [Pasted(seed: seed, from: from, to: end)]
    }

    /// The copies are selected, so the next ones go behind them; the playhead stays.
    private func duplicate(_ given: Set<EntityID>?) async throws -> JSONValue {
        try await inTurn { [self] in
            let held = given ?? timeline.selection, mode = timelineSettings.landing, follows = handFollows, ids = Landing.IDs()
            guard !held.isEmpty else { throw EditorError.invalid("Select clips first") }
            let (made, aside) = try await land("Copied") { Landing.duplicate(held, mode, follows: follows, ids: ids, in: $0) }
            say([aside])
            return .object(["clips": .array(made.sorted().map { .string($0.raw) })].merging(aside.map { ["note": .string($0)] } ?? [:]) { $1 })
        }
    }

    /// Where the person sees the playhead: a seek may still be on its way there.
    var playhead: Time { timeline.pendingSeek ?? runtime.player.currentTime }

    /// Edits by key, one after another: the second of two quick ones starts
    /// from the playhead and the selection the first one left.
    func inTurn<T: Sendable>(_ work: @escaping @MainActor () async throws -> T) async throws -> T {
        let before = turn
        let mine = Task { @MainActor in
            await before?.value
            return try await work()
        }
        turn = Task { _ = await mine.result }
        return try await mine.value
    }

    /// Does what `make` works out, as one step, and selects and returns the clips it made,
    /// with a word about it when they are not where they were asked to be.
    private func land(_ done: String, _ make: (Project) -> Landing.Move) async throws -> (clips: Set<EntityID>, aside: String?) {
        guard let session = openSession else { throw EditorError.invalid("Open or create a project first") }
        var made = Set<EntityID>(), aside: String?
        try await edit(in: session) { p in
            let m = make(p)
            if let why = m.why { throw EditorError.invalid(why) }
            let clips = m.commands.flatMap { ($0 as? PasteClips)?.clips.map(\.clip) ?? [] }
            made = Set(clips.map(\.id))
            aside = m.aside.flatMap { why in clips.map(\.start).min().map { "\(done) at \(Self.format($0)): \(why)" } }
            return m.commands
        }
        // An agent may have taken one away already.
        made = made.filter { (try? project?.locate(clip: $0)) != nil }
        timeline.select(made.sorted())
        timeline.reveal(made)
        return (made, aside)
    }

    /// After an undo or a redo of a paste or an addition the playhead is where it was then,
    /// unless it was moved in between. Of that very step: its clips also come and
    /// go with other ones, as when a deletion, a change of version or an agent's move is undone.
    func followPastes(_ news: [HistoryRecord], in session: EditorSession) {
        let prior = followed
        followed = (session.instanceID, revision)
        guard let prior, prior.session == session.instanceID, !pastes.isEmpty, let p = project else { return }
        // Two quick undos can arrive together, and overlapping window loads
        // can deliver the same undo twice.
        for step in news where step.revision > prior.revision {
            guard step.op != .apply, let paste = pastes.last(where: step.brought) else { continue }
            let (was, to) = step.op == .redo ? (paste.from, paste.to) : (paste.to, paste.from)
            // A film that got shorter has pulled it back to its end already.
            guard !runtime.player.isPlaying, playhead == was || playhead == Time.min(was, p.duration) else { continue }
            timeline.go(to: to)
        }
    }

    private func split(at t: Time?, all: Bool) async throws -> JSONValue {
        guard let session = openSession else { throw EditorError.invalid("Open or create a project first") }
        return try await inTurn { [self] in
            var at = t ?? playhead, tracks: [EntityID] = []
            try await edit(in: session) { p in
                at = at.snapped(to: p.settings.frameRate)
                let cut = Blade.atPlayhead(at, selection: timeline.selection, all: all, in: p)
                if let why = cut.why { throw EditorError.invalid(why) }
                tracks = cut.tracks
                return [SplitAt(time: at, tracks: tracks)]
            }
            return .object(["time": .number(at.seconds), "tracks": .array(tracks.map { .string($0.raw) })])
        }
    }

    /// What stays of a clip that was selected is selected: cut from the front it is a new one.
    private func deleteToEdge(_ side: DeleteToClipEdge.Side, at t: Time?) async throws -> JSONValue {
        guard let session = openSession else { throw EditorError.invalid("Open or create a project first") }
        return try await inTurn { [self] in
            var at = t ?? playhead, tracks: [EntityID] = [], picked = Set<EntityID>(), known = Set<EntityID>()
            try await edit(in: session) { p in
                at = at.snapped(to: p.settings.frameRate)
                let cut = Blade.toEdge(at, side, selection: timeline.selection, in: p)
                if let why = cut.why { throw EditorError.invalid(why) }
                tracks = cut.tracks
                picked = Set(p.tracks.filter { tracks.contains($0.id) && Blade.under($0, at, side).map { timeline.selection.contains($0.id) } == true }.map(\.id))
                known = Set(p.tracks.flatMap { $0.clips.map(\.id) })
                return Blade.toEdge(at, side, on: tracks, in: p)
            }
            let left = project?.tracks.filter { picked.contains($0.id) }.flatMap { $0.clips.map(\.id) }.filter { !known.contains($0) } ?? []
            if !left.isEmpty { timeline.select(timeline.selection.filter { (try? project?.locate(clip: $0)) != nil }.union(left).sorted()) }
            return .object(["time": .number(at.seconds), "tracks": .array(tracks.map { .string($0.raw) })])
        }
    }

    /// A blade that was only held is put away when its key comes up.
    func watchHeldKeys() -> Any? {
        NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] e in
            let code = e.keyCode
            MainActor.assumeIsolated { self?.shuttle.release(code); self?.timeline.keyWentUp(code) }
            return e
        }
    }
}
