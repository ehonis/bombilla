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
        if updating { timeline.settingsChanged() }
        timelineBar.show(timeline.isCarrying ? timeline.way.mode : timelineSettings.landing, snapping: timelineSettings.snapping, keys: (key(of: "ui.landing"), key(of: "ui.snap")))
        timelineBar.show(timeline.tool, keys: HandTool.allCases.map { key(of: "ui.tool", ["tool": .string($0.rawValue)]) })
    }

    /// " (G)": the key of a tool as the keymap has it now, for a tooltip.
    private func key(of tool: String, _ args: [String: JSONValue] = [:]) -> String {
        runtime.keymap.current.bindings.first { $0.tool == tool && ($0.args ?? .object([:])) == .object(args) }.map { " (\(AppDelegate.glyphs($0.key)))" } ?? ""
    }

    /// Imports files and puts them on the timeline, the way a person expects:
    /// footage at the end of the main track, pictures and sound on a free
    /// track at the playhead. One undo step.
    func importAndAppend(_ urls: [URL]) async {
        guard let session = openSession, let p = project else { return show("Open or create a project first") }
        let files = Incoming(urls: urls, layers: [], in: p, prober: runtime.editor.prober) {}
        await files.reading?.value
        await place(files, in: session, footageAtEnd: true)
        timeline.zoomToFit()
    }

    /// Puts files and layers of the library at the playhead.
    func addAtPlayhead(_ assets: [MediaAsset]) async {
        guard let session = openSession, let p = project else { return }
        let urls = assets.filter { $0.layer == nil }.map { URL(fileURLWithPath: $0.path) }
        await place(Incoming(urls: urls, layers: assets.filter { $0.layer != nil }.map(\.id), in: p, prober: runtime.editor.prober) {}, in: session, footageAtEnd: false)
    }

    private func place(_ files: Incoming, in session: EditorSession, footageAtEnd: Bool) async {
        let playhead = timeline.pendingSeek ?? runtime.player.currentTime, mode = timelineSettings.landing, ids = Landing.IDs()
        guard await perform(in: session, { p in
            let end = p.tracks.first { $0.kind == .main }?.end
            return files.commands(in: p) { Landing.addAtPlayhead($0, playhead, mode, footageAt: footageAtEnd ? end : nil, ids: ids, in: p) }
        }) else { return }
        if let p = project, let trouble = files.trouble(in: p) { show(trouble) }
        let clips = Set(files.items.map(\.clip)).filter { (try? project?.locate(clip: $0)) != nil }
        guard !clips.isEmpty else { return }
        timeline.select(clips.sorted())
        timeline.reveal(clips)
    }
}
