import AppKit
import EditorCore
import EditorKit

/// The self-test's part on going to another place with something in the hand,
/// and on the timeline's keys where there is no timeline.
extension MainWindowController {
    func testLeaving(asset: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        defer {
            go(to: .edit)
            timeline.tool = .select
            timeline.select([])
        }
        go(to: .edit)
        guard let (main, _, a, b, _, _, start) = try await stage(asset) else { return check("a timeline to leave", false, "") }
        func s(_ x: Double) -> Time { Time(seconds: x) }
        func point(_ t: Double) -> NSPoint { timeline.point(at: s(t), track: main) ?? .zero }
        func steps() async -> Int { await runtime.editor.session?.revision ?? 0 }
        _ = try await call("player.seek", ["time": .number(0)])
        _ = await until { self.runtime.player.currentTime == .zero && self.runtime.player.built?.duration == start.duration }
        let r = await steps(), under = NSPoint(x: timeline.xPosition(s(3)), y: point(0).y + 60)

        // Held, half way, while the window goes elsewhere. Then the mouse goes on and comes up.
        // `picks`: what is selected after it. Taking hold of a clip selects it, as a press does.
        let holds: [(name: String, tool: HandTool, from: () -> NSPoint?, by: CGSize, keys: NSEvent.ModifierFlags, picks: EntityID)] = [
            ("a box", .select, { under }, .init(width: 80, height: -60), [], a),
            ("the volume", .select, { self.timeline.soundPoint(b, nil) }, .init(width: 0, height: 20), [], b),
            ("a fade", .select, { self.timeline.soundPoint(b, .start) }, .init(width: 46, height: 0), .control, b),
            ("a copy", .select, { point(5) }, .init(width: 200, height: 0), [.option, .control], b),
            ("a box not yet drawn", .select, { under }, .zero, [], a),
            ("empty space under the blade", .blade, { under }, .zero, [], a),
        ]
        for h in holds {
            go(to: .edit)
            window?.contentView?.layoutSubtreeIfNeeded()
            timeline.tool = h.tool
            timeline.select([a])
            guard let p = h.from() else { check("\(h.name) to hold", false, ""); continue }
            let d = HandDrag(self, at: p, h.keys)
            if h.by != .zero { d.go(by: h.by.width, h.by.height, h.keys) }
            let held = timeline.drag != nil && (h.by == .zero || timeline.boxed != nil || timeline.plan != nil)
            go(to: .color)
            let gone = timeline.drag == nil && timeline.boxed == nil && timeline.plan == nil
            d.go(by: 30, 10, h.keys)
            d.letGo()
            try? await Task.sleep(nanoseconds: 200_000_000)
            let same = await currentProject()?.tracks == start.tracks, now = await steps()
            check("\(h.name), held on the way out of Edit, is put back", held && gone && same && now == r && timeline.selection == [h.picks] && timeline.playhead == .zero && timeline.tool == h.tool,
                  "held \(held), gone \(gone), \(now - r) steps, selected \(timeline.selection.count), playhead \(timeline.playhead.seconds)")
        }

        // The blade over a clip: its frame does not go along.
        go(to: .edit)
        timeline.tool = .blade
        timeline.mouseMoved(with: mouse(.mouseMoved, point(5)))
        let shown = await until { self.playerView.stillImage != nil }
        go(to: .color)
        let clear = await until(1) { self.playerView.stillImage == nil && !self.previewShown }
        check("the frame under the blade stays in Edit", shown && clear && timeline.aim == nil && timeline.hovering == nil && NSCursor.current == .arrow, "shown \(shown), clear \(clear)")
        go(to: .edit)
        check("  and the blade is still the tool there", timeline.tool == .blade && timelineBar.hands.value == "blade" && timeline.aim == nil, "")
        timeline.tool = .select
        press(11, "b", [])
        _ = await until(1) { self.timeline.tool == .blade }
        go(to: .plan)
        check("one that is only held is put away", timeline.tool == .select && timeline.heldKey == nil, "")
        press(11, "b", [], up: true)

        // The keys, with something copied and a clip under the playhead.
        go(to: .edit)
        _ = try await call("player.seek", ["time": .number(1)])
        _ = await until { self.timeline.playhead == s(1) && self.runtime.player.currentTime == s(1) }
        timeline.select([a])
        copy(nil)
        let copied = copiedClips
        timeline.select([b])
        var took: [String] = []
        for p in places where p.name != .edit {
            for tab in p.tabs.isEmpty ? [""] : p.tabs {
                go(to: p.name, tab: tab.isEmpty ? nil : tab)
                for k in ["a", "b", "cmd+b", "cmd+v", "cmd+d", "cmd+x"] where handleKey(k) { took.append("\(p.name) \(tab): \(k)") }
                paste(nil)
                cut(nil)
                if !keyCounts("ui.copy") { copy(nil) }
            }
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        let now = await steps(), same = await currentProject()?.tracks == start.tracks
        check("A, B, ⌘B, cut, paste and duplicate do nothing outside Edit", took.isEmpty && now == r && same && timeline.tool == .select && copiedClips == copied && timeline.playhead == s(1),
              "\(took.joined(separator: ", ")), \(now - r) steps, \(copiedClips == copied)")
    }
}
