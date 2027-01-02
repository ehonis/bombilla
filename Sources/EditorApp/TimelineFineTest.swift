import AppKit
import EditorCore
import EditorKit

/// The self-test's part on the fine work: slip, slide, a cut moved, the nudge
/// keys, track heights, solo, the order of tracks and the in and out marks.
extension MainWindowController {
    func testFine(asset: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        let before = timelineSettings
        defer {
            timeline.markedRange = nil
            try? runtime.editor.settings.update { $0.timeline = before }
            dragSettingsChanged()
        }
        try runtime.editor.settings.update { $0.timeline = .init() }
        guard let (main, over, a, b, _, o, start) = try await stage(asset) else { return check("a timeline to work on", false, "") }
        try await testSlipButtons(start, a, check)
        await testNavigation(start, a, main, check)
        let frame = start.settings.frameRate.frameDuration
        func s(_ x: Double) -> Time { Time(seconds: x) }
        func told(_ p: Project?) -> String {
            (p?.tracks ?? []).map { t in "\(t.name): " + t.clips.map { "\($0.start.seconds)-\($0.end.seconds) @\($0.sourceStart.seconds)" }.joined(separator: ", ") }.joined(separator: " | ")
        }
        func spans(_ p: Project?, _ track: EntityID) -> [[Double]] { (p?.tracks.first { $0.id == track }?.clips ?? []).map { [$0.start.seconds, $0.end.seconds] } }
        func revision() async -> Int? { await runtime.editor.session?.revision }
        /// Takes back what was done: one undo brings the start again.
        func undone(_ name: String) async {
            _ = await until { self.timeline.plan == nil && self.timeline.drag == nil }
            _ = handleKey("cmd+z")
            check("  (\(name)) one undo takes it back", await until { let p = await self.currentProject(); return p?.tracks == start.tracks && self.timeline.project?.tracks == start.tracks }, told(await currentProject()))
        }

        // Slip: 1 s to the right shows what came 1 s earlier. 40 points are a second here.
        var r = await revision()
        if let d = HandDrag(self, clip: b, [.command, .option]) {
            d.go(by: 40, 0, [.command, .option])
            check("⌥⌘ slips: the footage goes with the mouse", clip(timeline.shown, b)?.sourceStart == s(4) && spans(timeline.shown, main) == spans(start, main), told(timeline.shown))
            check("  and says by how much", timeline.plan?.label.hasPrefix("Slip +1.00 s") == true, timeline.plan?.label ?? "no plan")
            check("  with its first and last frames in the picture", await until { self.playerView.pair.says?.first?.hasPrefix("First frame") == true }, playerView.pair.says?.joined(separator: " | ") ?? "none")
            d.go(by: 400, 0, [.command, .option])
            check("  no further than the file", clip(timeline.shown, b)?.sourceStart == .zero && timeline.plan?.note == "Start of the file", timeline.plan?.note ?? "")
            press(53, "\u{1b}", [.command, .option])
            check("Escape takes a slip back", await until(1) { self.timeline.drag == nil } && timeline.shown?.tracks == start.tracks, "")
            check("  and there is no step", await revision() == r, "")
            check("  and the picture is back", await until { self.playerView.pair.says == nil }, "")
        }
        if let d = HandDrag(self, clip: b, [.command, .option]) {
            d.go(by: -40, 0, [.command, .option])
            d.letGo()
            check("letting go slips the clip", await until { self.clip(await self.currentProject(), b)?.sourceStart == s(6) }, told(await currentProject()))
            await undone("slip")
        }
        r = await revision()
        if let d = HandDrag(self, clip: b, [.command, .option]) {
            d.go(by: 30, 0, [.command, .option])
            d.go(by: -30, 0, [.command, .option])
            d.letGo()
            _ = await until(1) { self.timeline.plan == nil }
            check("back where it began it is no step", await revision() == r, "")
        }

        // Slide.
        timeline.select([])
        if let d = HandDrag(self, clip: b, [.command, .shift]) {
            d.go(by: 44, 0, [.command, .shift, .control])
            check("⇧⌘ slides: the neighbors give and take the room", spans(timeline.shown, main) == [[0, 5.1], [5.1, 9.1], [9.1, 12]] && clip(timeline.shown, b)?.sourceStart == s(5), told(timeline.shown))
            check("  with the frames beside it in the picture", await until { self.playerView.pair.says?.last?.contains("first frame") == true }, playerView.pair.says?.joined(separator: " | ") ?? "none")
            d.go(by: 300, 0, [.command, .shift, .control])
            check("  until one frame is left", abs((clip(timeline.shown, b)?.end.seconds ?? 0) - 12 + frame.seconds) < 0.001 && timeline.plan?.limited == true, timeline.plan?.note ?? "")
            d.go(by: -300, 0, [.command, .shift, .control])
            d.letGo()
            check("letting go slides the clip", await until { spans(await self.currentProject(), main) == [[0, 5.1], [5.1, 9.1], [9.1, 12]] }, told(await currentProject()))
            await undone("slide")
        }
        if let d = HandDrag(self, clip: o, [.command, .shift]) {
            d.go(by: 76, 0, [.command, .shift])
            check("a slide catches on edges", clip(timeline.shown, o)?.start == s(4) && timeline.plan?.snappedTo == s(4), told(timeline.shown))
            press(53, "\u{1b}", [.command, .shift])
            check("Escape takes a slide back", await until(1) { self.timeline.drag == nil } && timeline.shown?.tracks == start.tracks, "")
        }

        // A cut, and what a trim says.
        timeline.select([])
        let y = timeline.point(at: .zero, track: main)?.y ?? 0
        var d = HandDrag(self, at: NSPoint(x: timeline.xPosition(s(4)) - 3, y: y), .command)
        d.go(by: 20, 0, [.command, .control])
        check("⌘ on an edge moves the cut, and says what is left", timeline.plan?.label.hasPrefix("Roll +0.50 s") == true && timeline.plan?.note.contains("of footage left") == true, "\(timeline.plan?.label ?? "") \(timeline.plan?.note ?? "")")
        check("  with both sides in the picture", await until { self.playerView.pair.says?.first?.contains("last frame") == true }, playerView.pair.says?.joined(separator: " | ") ?? "none")
        d.go(by: 0, 0, .control)
        check("  one side again without ⌘", await until { self.playerView.pair.says == nil && self.previewShown }, "")
        let frames = Int((0.5 / frame.seconds).rounded())
        check("a trim speaks of seconds, frames and footage left", timeline.plan?.label == "Ripple +0.50 s  +\(frames) frames" && timeline.plan?.note.contains("4.50 s long") == true && timeline.plan?.note.contains("footage left") == true, "\(timeline.plan?.label ?? "") \(timeline.plan?.note ?? "")")
        d.cancel()

        // , and .
        timeline.select([b])
        _ = handleKey(".")
        let slid = await until { let p = await self.currentProject(); return self.clip(p, b)?.start == s(4) + frame && self.clip(p, a)?.end == s(4) + frame }
        check(". slides a clip of the main track that touches others", slid, told(await currentProject()))
        await undone("nudge")
        timeline.select([a])
        r = await revision()
        _ = handleKey(".")
        check("  and says why it cannot", await until { self.message?.0 == "Nothing before it can fill the gap" }, message?.0 ?? "")
        check("  without a step", await revision() == r, "")

        // Heights.
        timeline.select([])
        func height(_ t: EntityID) -> CGFloat { timeline.rows.first { $0.track.id == t }?.height ?? -1 }
        let low = height(over), tall = height(main)
        check("a track over the film has room for its name and its pictures", low == 54, "\(low)")
        if let p = timeline.linePoint(over) {
            d = HandDrag(self, at: p)
            d.go(by: 0, 60)
            check("the line under a name makes the track taller", height(over) == low + 60 && height(main) == tall, "\(height(over))")
            press(53, "\u{1b}", [])
            check("Escape takes that back", await until(1) { self.timeline.drag == nil } && height(over) == low, "\(height(over))")
            d = HandDrag(self, at: p)
            d.go(by: 0, 40)
            d.letGo()
            check("letting go keeps it, in the settings", height(over) == low + 40 && timelineSettings.heights[over.raw] == Double(low + 40), "\(height(over))")
            if let p = timeline.linePoint(over) { _ = HandDrag(self, at: p, clicks: 2) }
            check("a double click resets it", height(over) == low && timelineSettings.heights.isEmpty, "\(height(over))")
        }
        if let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 50, wheel2: 0, wheel3: 0), let p = timeline.linePoint(main) {
            e.flags = .maskAlternate
            // An event made here has no window, so the view takes its place on the screen for one in the window.
            let at = timeline.convert(p, to: nil)
            e.location = CGPoint(x: at.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - at.y)
            if let n = NSEvent(cgEvent: e) { timeline.scrollWheel(with: n) }
            check("⌥ and a scroll over the names makes all tracks taller", height(over) > low + 10 && height(main) > tall + 10, "\(height(over)) \(height(main))")
            check("  kept once it stops", await until { self.timelineSettings.heights.count == 2 }, "\(timelineSettings.heights.count)")
            try runtime.editor.settings.update { $0.timeline.heights = [:] }
            dragSettingsChanged()
            check("  and as it was after a reset in the settings", height(over) == low, "\(height(over))")
        }

        // Solo.
        if let p = timeline.headerButtonPoint(main, .solo) {
            HandDrag(self, at: p).letGo()
            check("the headphones solo a track", await until { await self.currentProject()?.tracks.first { $0.id == main }?.solo == true }, "")
            _ = await until { self.timeline.project?.tracks.first { $0.id == main }?.solo == true }
            let p = await currentProject()
            check("  the others fall silent", p?.tracks.allSatisfy { p!.hears($0) == ($0.id == main) } == true && p?.soloed != nil, "")
            await undone("solo")
        }

        // The order of tracks.
        func made(_ r: JSONValue) -> EntityID { EntityID(r["applied"]?.arrayValue?.first?["args"]?["id"]?.stringValue ?? "") }
        let top = made(try await call("track.add", ["kind": .string("overlay"), "name": .string("Top")]))
        _ = await until { self.timeline.rows.first?.track.id == top }
        r = await revision()
        func names() -> [String] { timeline.rows.map(\.track.name) }
        let was = names()
        if let q = timeline.linePoint(top) {
            d = HandDrag(self, at: NSPoint(x: q.x, y: q.y - 40))
            d.go(by: 0, 40)
            check("a track held by its name goes under the next one", names().prefix(2) == ["Over", "Top"], names().joined(separator: ", "))
            press(53, "\u{1b}", [])
            check("Escape puts it back", await until(1) { self.timeline.drag == nil } && names() == was, names().joined(separator: ", "))
            d = HandDrag(self, at: NSPoint(x: q.x, y: q.y - 40))
            d.go(by: 0, 40)
            d.letGo()
            check("letting go keeps the new order", await until { await self.currentProject()?.tracksShown.prefix(2).map(\.name) == ["Over", "Top"] }, "")
            _ = await until { self.timeline.plan == nil }
            _ = handleKey("cmd+z")
            check("  one undo takes it back", await until { await self.currentProject()?.tracksShown.map(\.name) == was }, "")
        }
        _ = handleKey("cmd+z")
        _ = await until { let p = await self.currentProject(); return p?.tracks == start.tracks && self.timeline.project?.tracks == start.tracks }

        try await testPinnedRuler(check)

        // The marks.
        func marks() -> [Double] { timeline.markedRange.map { [$0.start.seconds, $0.end.seconds] } ?? [] }
        func seek(_ t: Double) async throws {
            _ = try await call("player.seek", ["time": .number(t)])
            _ = await until { self.runtime.player.currentTime == s(t) && self.timeline.playhead == s(t) }
        }
        r = await revision()
        try await seek(3)
        _ = handleKey("i")
        check("I marks from the playhead to the end", await until { marks() == [3, 12] }, "\(marks())")
        try await seek(7)
        _ = handleKey("o")
        check("O ends the range", await until { marks() == [3, 7] }, "\(marks())")
        HandDrag(self, at: NSPoint(x: timeline.xPosition(s(9)), y: timeline.rulerY)).letGo()
        HandDrag(self, at: NSPoint(x: timeline.xPosition(s(10)), y: y + 60)).letGo()
        check("clicks elsewhere leave the marks", marks() == [3, 7] && timeline.playhead == s(10), "\(marks())")
        if let p = timeline.markPoint(.start) {
            d = HandDrag(self, at: p)
            d.go(by: -46, 0, .control)
            check("a mark is dragged on the ruler", marks() == [3 - 46.0 / 40, 7] || abs((marks().first ?? 0) - 1.85) < frame.seconds, "\(marks())")
            press(53, "\u{1b}", [])
            check("Escape puts it back", await until(1) { self.timeline.drag == nil } && marks() == [3, 7], "\(marks())")
            d = HandDrag(self, at: p)
            d.go(by: 38, 0)
            d.letGo()
            check("it catches on a cut", marks() == [4, 7], "\(marks())")
        }
        check("none of it is a step", await revision() == r, "")
        _ = handleKey("alt+x")
        check("⌥X clears them", await until { marks().isEmpty }, "\(marks())")
        _ = try await call("ui.mark", ["in": .number(1), "out": .number(2)])
        timeline.select([a])
        _ = handleKey("escape")
        _ = await until { self.timeline.selection.isEmpty }
        check("Escape clears the selection first", marks() == [1, 2], "\(marks())")
        _ = handleKey("escape")
        check("  and then the marks", await until { marks().isEmpty }, "\(marks())")
        check("an agent cannot mark backwards", (try? await call("ui.mark", ["in": .number(5), "out": .number(2)])) == nil, "")
    }
}
