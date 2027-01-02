import AppKit
import EditorCore
import EditorKit

/// The self-test's part on cutting by hand: what follows a shot, what Q and W
/// take, who makes room, and the gaps, keys and marks around it.
extension MainWindowController {
    func testEdits(asset: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        let before = timelineSettings
        defer {
            try? runtime.editor.settings.update { $0.timeline = before }
            dragSettingsChanged()
        }
        try runtime.editor.settings.update { $0.timeline = .init() }
        guard let (main, over, a, b, c, o, start) = try await stage(asset), let file = try? start.asset(asset) else { return check("a timeline to cut", false, "") }
        comeForward()
        func s(_ x: Double) -> Time { Time(seconds: x) }
        func spans(_ p: Project?, _ track: EntityID) -> [[Double]] { (p?.tracks.first { $0.id == track }?.clips ?? []).map { [$0.start, $0.end].map { ($0.seconds * 100).rounded() / 100 } } }
        func told(_ p: Project?) -> String { "\(spans(p, main)) | \(spans(p, over))" }
        func seek(_ t: Double) async {
            _ = try? await call("player.seek", ["time": .number(t)])
            _ = await until { self.timeline.pendingSeek == nil && self.timeline.playhead == s(t) && self.runtime.player.currentTime == s(t) }
        }
        /// Waits for what was done, looks at more, and takes it back in one step.
        func result(_ name: String, main m: [[Double]], over v: [[Double]], from: Project? = nil, _ also: () -> Bool = { true }) async {
            let was = from ?? start
            var now: Project?
            let ok = await until { now = await self.currentProject(); return spans(now, main) == m && spans(now, over) == v && self.timeline.project?.tracks == now?.tracks && self.timeline.plan == nil }
            let more = await until(1, also)
            check(name, ok && more, told(now) + (more ? "" : ", the rest is not so"))
            if now?.tracks != was.tracks { _ = handleKey("cmd+z") }
            check("  (\(name)) one undo takes it back", await until { let p = await self.currentProject(); return p?.tracks == was.tracks && self.timeline.project?.tracks == was.tracks }, "")
        }
        func shownStart(_ id: EntityID) -> Double { clip(timeline.shown, id).map { ($0.start.seconds * 100).rounded() / 100 } ?? -1 }
        let whole = [[0.0, 4], [4, 8], [8, 12]], title = [[2.0, 5]]

        // The ruler keeps what is picked.
        timeline.select([b])
        HandDrag(self, at: NSPoint(x: timeline.xPosition(s(6)), y: timeline.rulerY)).letGo()
        check("a click on the ruler keeps the selection", timeline.selection == [b] && timeline.playhead == s(6), "\(timeline.selection.count) selected")
        press(53, "\u{1b}", [])
        check("Escape still clears it", await until(1) { self.timeline.selection.isEmpty }, "")
        timeline.select([b])
        HandDrag(self, at: timeline.point(at: s(10), track: over) ?? .zero).letGo()
        check("so does a click on empty track space", timeline.selection.isEmpty, "")
        _ = await until { self.timeline.pendingSeek == nil && self.runtime.player.currentTime == s(10) }

        // Q and W, and their buttons.
        await seek(3)
        timeline.select([o])
        press(12, "q", [])
        await result("Q takes the start of the selected title and moves nothing else", main: whole, over: [[3, 5]]) { self.timeline.selection.count == 1 && self.timeline.selection.first == self.timeline.project?.tracks.last?.clips.first?.id }
        await seek(4)
        timeline.select([o])
        press(13, "w", [])
        await result("W takes its end", main: whole, over: [[2, 4]])
        await seek(6)
        timeline.select([])
        press(13, "w", [])
        await result("with nothing selected W shortens the shot, and the film closes up", main: [[0, 4], [4, 6], [6, 10]], over: title)
        await seek(3)
        timeline.select([o])
        func button(_ tip: String) -> SoftButton? { timelineBar.allSubviews.compactMap { $0 as? SoftButton }.first { $0.toolTip?.hasPrefix(tip) == true } }
        check("the two buttons say what they take", button("Delete the clip's start, up to the playhead") != nil && button("Delete the clip's end, from the playhead") != nil, "")
        button("Delete the clip's start")?.performClick(nil)
        await result("the button does the same as Q", main: whole, over: [[3, 5]])

        // Titles go with their shot.
        timeline.select([])
        await seek(1)
        press(12, "q", [])
        await result("a title goes with its shot when the start is cut off", main: [[0, 3], [3, 7], [7, 11]], over: [[1, 4]])
        if let d = HandDrag(self, clip: c) {
            d.move(to: s(-0.5), .track(main), .control)
            let note = timeline.plan?.note ?? ""
            check("a drag says and shows what follows", note.contains("1 clip follows") && shownStart(o) == 6, "\(note), title at \(shownStart(o))")
            d.letGo()
            await result("a title follows its shot to another place", main: whole, over: [[6, 9]]) { self.timeline.project?.tracks.first { $0.id == main }?.clips.first?.id == c }
        } else { check("a shot to drag", false, "") }
        timelineBar.along.performClick(nil)
        check("the button beside Snapping turns it off", await until(1) { !self.timelineSettings.follow && self.timelineBar.along.state == .off }, "")
        timeline.select([])
        await seek(1)
        press(12, "q", [])
        await result("then the title stays", main: [[0, 3], [3, 7], [7, 11]], over: title)
        timelineBar.along.performClick(nil)
        _ = await until(1) { self.timelineSettings.follow }
        try await EditContext.$current.withValue(EditContext(author: Author(kind: .agent, id: "cutter"))) {
            _ = try await self.call("timeline.deleteToEdge", ["time": .number(1), "side": .string("left")])
        }
        await result("an agent's cut leaves the title unless it asks", main: [[0, 3], [3, 7], [7, 11]], over: title)

        // The neighbor moves, not the hand.
        let r = try await call("clip.add", ["asset": .string(asset.raw), "track": .string(over.raw), "start": .number(6), "sourceStart": .number(5), "sourceDuration": .number(2)])
        let t = EntityID(r["applied"]?.arrayValue?.first?["args"]?["id"]?.stringValue ?? "")
        guard let two = await currentProject(), await until(2, { self.timeline.project?.tracks == two.tracks }) else { return check("two titles", false, "") }
        if let d = HandDrag(self, clip: o) {
            d.move(to: s(4), .track(over), .control)
            check("a title stays at the mouse and the next one makes room", shownStart(o) == 4 && shownStart(t) == 7, "\(shownStart(o)), \(shownStart(t))")
            d.move(to: s(3.4), .track(over), .control)
            check("within 24 points it goes back to fit", shownStart(o) == 3 && shownStart(t) == 6, "\(shownStart(o)), \(shownStart(t))")
            d.move(to: s(4), .track(over), .control)
            d.letGo()
            await result("what was shown is what happens", main: whole, over: [[4, 7], [7, 9]], from: two)
        } else { check("a title to drag", false, "") }
        _ = handleKey("cmd+z")
        _ = await until { self.timeline.project?.tracks == start.tracks }

        try await testWaitingDrop(URL(fileURLWithPath: file.path), main, start, check)

        // What is switched on is not amber: that is for what is picked.
        let bar = timelineBar
        check("switches that are on are not amber", bar.magnet.state == .on && bar.along.state == .on && ![bar.magnet, bar.along, bar.follow].contains { $0.color == Theme.you } && bar.zoom.isView, "")

        // A gap: click, Delete, and the menu.
        _ = try await call("clip.remove", ["ids": .array([.string(b.raw)]), "ripple": .bool(false)])
        guard let open = await currentProject(), await until(2, { self.timeline.project?.tracks == open.tracks }) else { return }
        let hole = timeline.point(at: s(6), track: main) ?? .zero
        HandDrag(self, at: hole).letGo()
        check("a click picks the gap", timeline.pickedGap?.range == TimeRange(start: s(4), end: s(8)) && timeline.selection.isEmpty, "")
        press(53, "\u{1b}", [])
        check("Escape lets go of it", await until(1) { self.timeline.pickedGap == nil }, "")
        HandDrag(self, at: hole).letGo()
        press(51, "\u{7f}", [])
        await result("Delete closes the picked gap", main: [[0, 4], [4, 8]], over: title, from: open)
        let items = timeline.menu(for: mouse(.rightMouseDown, hole))?.items ?? []
        if let close = items.first(where: { $0.title == "Close This Gap" }), let action = close.action {
            NSApp.sendAction(action, to: close.target, from: close)
            await result("so does its menu", main: [[0, 4], [4, 8]], over: title, from: open)
        } else { check("so does its menu", false, items.map(\.title).joined(separator: ", ")) }
        _ = handleKey("cmd+z")
        _ = await until { self.timeline.project?.tracks == start.tracks }

        // The playhead and clips catch.
        timeline.select([])
        let d = HandDrag(self, at: NSPoint(x: timeline.xPosition(s(6)), y: timeline.rulerY))
        d.go(NSPoint(x: timeline.xPosition(s(8)) + 5, y: timeline.rulerY))
        let caught = timeline.playhead
        d.go(by: 0, 0, .control)
        let free = timeline.playhead
        d.letGo()
        check("the dragged playhead catches on a cut, and ⌃ lets it pass", caught == s(8) && free > s(8), "\(caught.seconds), \(free.seconds)")
        await seek(1)
        timeline.markedRange = (s(6.5), s(11))
        if let held = HandDrag(self, clip: o) {
            held.move(to: s(6.6), .track(over))
            check("a clip catches on the in mark", shownStart(o) == 6.5, "\(shownStart(o))")
            held.cancel()
        }
        timeline.markedRange = nil
        _ = await until { self.timeline.plan == nil }

        // All tracks.
        await seek(3)
        timeline.select([])
        menuKey(11, [.maskCommand, .maskShift])
        await result("⇧⌘B cuts every track", main: [[0, 3], [3, 4], [4, 8], [8, 12]], over: [[2, 3], [3, 5]])
        await seek(4)
        press(0, "a", [.command, .option])
        check("⌥⌘A selects from the playhead on", await until(1) { self.timeline.selection == [b, c] }, "\(timeline.selection.count) selected")

        // Keyframes of the selected clip.
        _ = try await call("clip.setKeyframes", ["clip": .string(b.raw), "property": .string("scale"), "keyframes": .array([5.0, 7].map { .object(["time": .number($0), "value": .number($0 / 5)]) })])
        _ = await until { self.timeline.clip(b)?.keyframes.isEmpty == false }
        timeline.select([b])
        let revision = await runtime.editor.session?.revision
        if let p = timeline.keyPoint(b, 1) {
            HandDrag(self, at: p).letGo()
            let same = await runtime.editor.session?.revision == revision
            check("a click on a diamond goes to that key", timeline.playhead == s(7) && timeline.selection == [b] && same, "\(timeline.playhead.seconds)")
        } else { check("a click on a diamond goes to that key", false, "no diamond") }

        // More tracks than fit: the film itself is in view.
        for _ in 0..<8 { _ = try await call("track.add", ["kind": .string("overlay")]) }
        _ = await until { self.timeline.rows.count == 10 }
        timeline.zoomToFit()
        let lane = timeline.rows.first { $0.track.id == main }, seen = timeline.visibleRect
        check("the whole film shows the main track", lane.map { $0.y + $0.height <= seen.maxY + 1 && $0.y >= seen.minY + timeline.rulerHeight } == true && seen.minX == 0, "\(lane?.y ?? -1) in \(seen)")
        // So far out that the cuts are 4 points apart, it runs free.
        timeline.pixelsPerSecond = 1
        let far = HandDrag(self, at: NSPoint(x: timeline.xPosition(s(1)), y: timeline.rulerY))
        far.go(NSPoint(x: timeline.xPosition(s(7)), y: timeline.rulerY))
        check("where cuts are too close to aim at, the playhead runs free", abs(timeline.playhead.seconds - 7) < 0.1, "\(timeline.playhead.seconds)")
        far.letGo()
        timeline.pixelsPerSecond = 40
        _ = a
    }

    /// A key as the keyboard sends it, straight to the menus. With Shift the system
    /// fills in other letters than a made-up event has, and the menus compare them.
    private func menuKey(_ code: CGKeyCode, _ flags: CGEventFlags) {
        guard let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true) else { return }
        e.flags = flags
        if let e = NSEvent(cgEvent: e) { _ = NSApp.mainMenu?.performKeyEquivalent(with: e) }
    }

    /// A drop that waits: who has the keyboard, what it says, and its two buttons.
    private func testWaitingDrop(_ video: URL, _ main: EntityID, _ start: Project, _ check: (String, Bool, String) -> Void) async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(video.pathExtension)
        try FileManager.default.createSymbolicLink(at: path, withDestinationURL: video)
        defer { try? FileManager.default.removeItem(at: path) }
        // Another window has the keyboard, as Finder's has after a drag from there.
        let other = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 120, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        for yes in [false, true] {
            other.makeKeyAndOrderFront(nil)
            let away = await until(2) { self.window?.isKeyWindow == false }
            let d = HandDrag(self, urls: [path])
            d.move(to: Time(seconds: 2), .track(main), [.command, .control])
            d.letGo()
            let mine = await until(2) { self.window?.isKeyWindow == true && self.window?.firstResponder === self.timeline }
            if !yes { check("a drop takes the keyboard", away && mine, "key elsewhere before \(away), here after \(mine)") }
            guard await until(2, { self.timeline.pendingOverwrite?.ready == true }), let w = timeline.waiting else { return check("the drop asks", false, "") }
            w.layoutSubtreeIfNeeded()
            if !yes {
                let text = w.text, facts = [timeline.plan?.label ?? "?", timeline.plan?.cost ?? "?"].map { text.range(of: $0) }, keys = text.range(of: "Return to apply")
                check("the question says its facts first", facts.allSatisfy { f in f.map { f in keys.map { f.upperBound <= $0.lowerBound } ?? true } ?? false }, text)
                check("and has its answers as buttons", [w.replace, w.cancel].allSatisfy { $0.frame.height == 24 && w.bounds.contains($0.frame) } && timeline.visibleRect.contains(w.frame), "\(w.frame) in \(timeline.visibleRect)")
            }
            let preview = timeline.plan?.project.tracks
            (yes ? w.replace : w.cancel).performClick(nil)
            let done = await until { self.timeline.waiting == nil && self.timeline.plan == nil && self.timeline.project?.tracks == (yes ? preview : start.tracks) }
            check(yes ? "Replace puts it there as shown" : "Cancel leaves the film as it was", done, "")
            if yes { _ = try await call("history.undo", [:]) }
            _ = await until { self.timeline.project?.tracks == start.tracks }
        }
    }
}
