import AppKit
import EditorCore
import EditorKit

/// Placing files and layers from the library, and the settings of a drag.
extension MainWindowController {
    var timelineSettings: UserSettings.TimelineSettings { runtime.editor.settings.current.timeline }

    /// The tools behind the switch and the snapping button on the timeline's bar.
    func timelineTools() -> [Tool] {
        let w = AppBox(value: self)
        return [
            Tool("ui.landing", .manage, "What happens when the person drops a clip on others: makeRoom (they move aside) or overwrite (it cuts away what is under it). The switch on the timeline's bar. Without mode it changes to the other one. For your own edits use mode on clip.add and clip.move.", [
                Parameter("mode", .oneOf(Landing.Mode.allCases.map(\.rawValue)), "makeRoom or overwrite"),
            ]) { editor, args in
                let word = try args.string("mode"), mode = word.flatMap(Landing.Mode.init)
                if word != nil, mode == nil { throw EditorError.invalid("mode is makeRoom or overwrite", parameter: "mode") }
                try editor.settings.update { $0.timeline.landing = mode ?? $0.timeline.landing.other }
                return try await MainActor.run { w.value.dragSettingsChanged(); return try JSONValue(encoding: w.value.timelineSettings) }
            },
            Tool("ui.snap", .manage, "Turn snapping on the timeline on or off, as the button on the timeline's bar does: dragged clips and edges catch on other edges, markers and the playhead.", [
                Parameter("on", .boolean, "Omit to switch it"),
            ]) { editor, args in
                let on = try args.bool("on")
                try editor.settings.update { $0.timeline.snapping = on ?? !$0.timeline.snapping }
                return try await MainActor.run { w.value.dragSettingsChanged(); return try JSONValue(encoding: w.value.timelineSettings) }
            },
        ]
    }

    /// The bar shows what a drag does now, the other mode too while ⌘ is held in one.
    func dragSettingsChanged(updating: Bool = true) {
        if updating {
            timeline.settingsChanged()
            (NSApp.delegate as? AppDelegate)?.refreshLanding()
        }
        let mode = timeline.pendingOverwrite?.at.way.mode ?? (timeline.isLanding ? timeline.way.mode : timelineSettings.landing)
        timelineBar.show(mode, snapping: timelineSettings.snapping, keys: (key(of: "ui.landing"), key(of: "ui.snap")))
        timelineBar.showAlong(timelineSettings.follow, key: key(of: "ui.follow"))
        timelineBar.show(timeline.tool, keys: HandTool.allCases.map { key(of: "ui.tool", ["tool": .string($0.rawValue)]) })
    }

    /// " (G)": the key of a tool as the keymap has it now, for a tooltip.
    private func key(of tool: String, _ args: [String: JSONValue] = [:]) -> String {
        runtime.keymap.current.bindings.first { $0.tool == tool && ($0.args ?? .object([:])) == .object(args) }.map { " (\(AppDelegate.glyphs($0.key)))" } ?? ""
    }

    /// Imports files and puts them on the timeline, the way a person expects:
    /// footage at the end of the main track, pictures and sound on a free
    /// track at the playhead. One undo step.
    func importAndAppend(_ urls: [URL], in session: EditorSession) async {
        await importAndAppend(.files(urls, []), in: session)
    }

    func importAndAppend(_ drop: MediaPoolPanel.Drop, in session: EditorSession) async {
        guard session === openSession, let p = project else { return show("Another project is open now, so nothing was added") }
        let files = Incoming(drop, in: p, prober: runtime.editor.prober) {}
        await files.reading?.value
        await place(files, in: session, footageAtEnd: true)
        if session === openSession { timeline.zoomToFit() }
    }

    /// Puts files and layers of the library at the playhead.
    func addAtPlayhead(_ assets: [MediaAsset], in session: EditorSession) async {
        await place(Incoming(library: assets), in: session, footageAtEnd: false)
    }

    /// One after another: the second of two quick ones starts from the playhead the first one left.
    private func place(_ files: Incoming, in session: EditorSession, footageAtEnd: Bool) async {
        _ = try? await inTurn { [self] in
            let from = playhead, mode = timelineSettings.landing, ids = Landing.IDs()
            guard await perform(in: session, { p in
                let end = p.tracks.first { $0.kind == .main }?.end
                return files.commands(in: p) { Landing.addAtPlayhead($0, from, mode, footageAt: footageAtEnd ? end : nil, ids: ids, in: p) }
            }), session === openSession else { return }
            if let p = project, let trouble = files.trouble(in: p) { show(trouble) }
            let clips = Set(files.items.map(\.clip)).filter { clip(project, $0) != nil }
            guard !clips.isEmpty else { return }
            timeline.select(clips.sorted())
            timeline.reveal(clips)
            if !footageAtEnd { goOn(after: clips, to: endOnMain(of: clips), from: from, seed: ids.seed) }
        }
    }

    /// Where the footage among `clips` ends. A title, a still or a sound lies over or under the
    /// film, so it leaves the playhead alone: nil.
    func endOnMain(of clips: Set<EntityID>) -> Time? {
        project?.tracks.filter { $0.kind == .main }.flatMap(\.clips).filter { clips.contains($0.id) }.map(\.end).max()
    }
}
