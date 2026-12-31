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
    /// The looks they wear.
    var looks: [Look]

    init(_ ids: Set<EntityID>, in p: Project) {
        project = p.id
        clips = p.tracks.flatMap { t in t.clips.filter { ids.contains($0.id) }.map { CopiedClip(track: t.id, clip: $0) } }
        kinds = Dictionary(uniqueKeysWithValues: p.tracks.map { ($0.id, $0.kind) })
        let worn = Set(clips.compactMap(\.clip.look))
        looks = p.looks.filter { worn.contains($0.id) }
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
            Tool("ui.paste", .write, "Paste what was copied (⌘V), each clip on the track it came from, by what the switch on the timeline's bar says: others make room, or are covered. The new clips are selected. For your own edits clip.paste takes clips directly.", [
                Parameter("time", .seconds, "Where the earliest of them starts; default the playhead"),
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
            Tool("ui.split", .write, "Cut at the playhead (⌘B): the selected clips it runs through, else the clip under it on the main track. Says so when there is nothing to cut. For your own edits use timeline.split.", [
                Parameter("time", .seconds, "Default the playhead"),
            ]) { _, args in
                try await w.value.split(at: try args.time("time"))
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
    /// tools were there name the commands under them.
    func timelineBinding(_ tool: String, _ args: JSONValue?) -> Bool {
        let own: String
        switch tool {
        case "timeline.split" where args?["tracks"] == .string("$selectedTracks"): own = "ui.split"
        case "clip.copyTo" where args?["ids"] == .string("$copied"): own = "ui.paste"
        case "clip.duplicate" where args?["ids"] == .string("$selection"): own = "ui.duplicate"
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
        case "ui.split", "ui.paste", "ui.duplicate": own = tool
        default: return false
        }
        Task {
            // What it says when nothing happens is for a person, without the tool's name.
            do { _ = try await uiTools.first { $0.name == own }?.call(runtime.editor, arguments: .object([:])) } catch {
                show((error as? EditorError)?.message ?? "\(error)")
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
        let at = t ?? timeline.pendingSeek ?? runtime.player.currentTime, mode = mode ?? timelineSettings.landing, ids = Landing.IDs()
        return try await land { Landing.paste(board.clips, kinds: board.kinds, at: at, mode, looks: board.looks, ids: ids, in: $0) }
    }

    private func duplicate(_ given: Set<EntityID>?) async throws -> JSONValue {
        let held = given ?? timeline.selection, mode = timelineSettings.landing, ids = Landing.IDs()
        guard !held.isEmpty else { throw EditorError.invalid("Select clips first") }
        return try await land { Landing.duplicate(held, mode, ids: ids, in: $0) }
    }

    /// Does what `make` works out, as one step, and shows the clips it made.
    private func land(_ make: (Project) -> Landing.Move) async throws -> JSONValue {
        guard let session = openSession else { throw EditorError.invalid("Open or create a project first") }
        let before = Set((await session.project).tracks.flatMap { $0.clips.map(\.id) })
        var why: String?, made = Set<EntityID>()
        let done = await perform(in: session) { p in
            let m = make(p)
            why = m.why
            made = Set(m.commands.flatMap { ($0 as? PasteClips)?.clips.map(\.clip.id) ?? [] })
            return m.commands
        }
        if let why { throw EditorError.invalid(why) }
        // `perform` has shown what went wrong.
        guard done else { return .object(["clips": .array([])]) }
        // Pieces of clips that were cut to let them in are not what was pasted.
        let now = made.filter { id in !before.contains(id) && (try? project?.locate(clip: id)) != nil }
        timeline.select(now.sorted())
        timeline.reveal(now)
        return .object(["clips": .array(now.sorted().map { .string($0.raw) })])
    }

    private func split(at t: Time?) async throws -> JSONValue {
        guard let session = openSession else { throw EditorError.invalid("Open or create a project first") }
        let p = await session.project, at = (t ?? timeline.pendingSeek ?? runtime.player.currentTime).snapped(to: p.settings.frameRate)
        let cut = Blade.atPlayhead(at, selection: timeline.selection, in: p)
        if let why = cut.why { throw EditorError.invalid(why) }
        let done = await perform([SplitAt(time: at, tracks: cut.tracks)], in: session)
        return .object(["time": .number(at.seconds), "tracks": .array(done ? cut.tracks.map { .string($0.raw) } : [])])
    }

    /// A blade that was only held is put away when its key comes up.
    func watchHeldKeys() -> Any? {
        NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] e in
            let code = e.keyCode
            MainActor.assumeIsolated { self?.timeline.keyWentUp(code) }
            return e
        }
    }
}
