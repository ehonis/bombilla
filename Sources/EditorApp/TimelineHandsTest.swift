import AppKit
import EditorCore
import EditorKit

/// The self-test's part on what the hand does on the timeline besides moving
/// clips: the box, the blade, copies, the clipboard, volume and fades.
extension MainWindowController {
    func testHands(asset: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        let before = timelineSettings
        defer {
            timeline.tool = .select
            try? runtime.editor.settings.update { $0.timeline = before }
            dragSettingsChanged()
        }
        try runtime.editor.settings.update { $0.timeline = .init() }
        guard let (main, over, a, b, c, o, start) = try await stage(asset) else { return check("a timeline to work on", false, "") }
        func s(_ x: Double) -> Time { Time(seconds: x) }
        func told(_ p: Project?) -> String {
            (p?.tracks ?? []).map { t in "\(t.name): " + t.clips.map { "\($0.start.seconds)-\($0.end.seconds)" }.joined(separator: ", ") }.joined(separator: " | ")
        }
        func spans(_ p: Project?, _ track: EntityID) -> [[Double]] { (p?.tracks.first { $0.id == track }?.clips ?? []).map { [$0.start.seconds, $0.end.seconds] } }
        /// Waits for what a gesture made, sees that it was one step and takes it back.
        func result(_ name: String, _ from: Int?, _ want: (Project) -> Bool) async {
            var now: Project?
            let ok = await until { now = await self.currentProject(); return want(now!) }
            check(name, ok, told(now))
            let steps = (await runtime.editor.session?.revision ?? 0) - (from ?? 0)
            _ = await until { self.timeline.plan == nil && self.timeline.project?.tracks == now?.tracks }
            _ = handleKey("cmd+z")
            let back = await until { let p = await self.currentProject(); return p?.tracks == start.tracks }
            check("  (\(name)) one undo takes it back", back, "\(steps) revisions, \(told(await currentProject()))")
            _ = await until { self.timeline.project?.tracks == start.tracks }
        }
        func revision() async -> Int? { await runtime.editor.session?.revision }
        func point(_ t: Double, _ track: EntityID) -> NSPoint { timeline.point(at: s(t), track: track) ?? .zero }

        // The box. It starts under the tracks, where there is nothing.
        let r0 = await revision(), under = NSPoint(x: timeline.xPosition(s(3)), y: point(0, main).y + 60)
        var d = HandDrag(self, at: under)
        d.go(point(5, main))
        check("a box lights what it touches", timeline.boxed == [a, b] && timeline.selection.isEmpty, "\(timeline.boxed?.count ?? -1)")
        d.go(NSPoint(x: timeline.xPosition(s(5)), y: point(5, over).y))
        check("also on the tracks above", timeline.boxed == [a, b, o], "\(timeline.boxed?.count ?? -1)")
        d.go(point(3.5, main))
        check("and lets go of what it leaves", timeline.boxed == [a], "\(timeline.boxed?.count ?? -1)")
        d.letGo()
        check("letting go selects them", timeline.selection == [a] && timeline.boxed == nil, "")
        d = HandDrag(self, at: under, .shift)
        d.go(point(5, main), .shift)
        d.letGo()
        check("⇧ adds what was not selected and takes out what was", timeline.selection == [b], "\(timeline.selection.count)")
        d = HandDrag(self, at: under)
        d.go(point(5, main))
        press(53, "\u{1b}", [])
        check("Escape puts the selection back", await until(1) { self.timeline.drag == nil } && timeline.selection == [b], "")
        _ = try await call("track.set", ["id": .string(over.raw), "locked": .bool(true)])
        _ = await until { self.timeline.project?.tracks.last?.locked == true }
        d = HandDrag(self, at: under)
        d.go(NSPoint(x: timeline.xPosition(s(5)), y: point(5, over).y))
        check("a locked track is left out", timeline.boxed == [a, b], "\(timeline.boxed?.count ?? -1)")
        d.letGo()
        _ = handleKey("cmd+z")
        _ = await until { self.timeline.project?.tracks == start.tracks }
        d = HandDrag(self, at: NSPoint(x: timeline.xPosition(s(7)), y: point(7, over).y))
        d.letGo()
        check("a click on nothing clears the selection and moves the playhead", timeline.selection.isEmpty && timeline.playhead == s(7), "\(timeline.playhead.seconds)")
        _ = await until { self.runtime.player.currentTime == s(7) }
        check("none of it changes the project", await currentProject()?.tracks == start.tracks, "")
        _ = r0

        // The blade.
        press(11, "b", [])
        check("B takes the blade", await until(1) { self.timeline.tool == .blade } && timelineBar.hands.value == "blade", "")
        var r = await revision()
        timeline.mouseMoved(with: mouse(.mouseMoved, point(1.5, main)))
        check("it shows where it cuts", timeline.aim?.time == s(1.5) && timeline.aim?.tracks == [main], "\(timeline.aim?.time.seconds ?? -1)")
        timeline.mouseMoved(with: mouse(.mouseMoved, NSPoint(x: timeline.xPosition(s(2)) + 5, y: point(0, main).y)))
        check("it catches on other edges", timeline.aim?.time == s(2) && timeline.aim?.caught == true, "\(timeline.aim?.time.seconds ?? -1)")
        HandDrag(self, at: point(1.5, main)).letGo()
        await result("a click cuts that clip there", r) { spans($0, main) == [[0, 1.5], [1.5, 4], [4, 8], [8, 12]] && spans($0, over) == [[2, 5]] }
        check("the playhead stays", timeline.playhead == s(7), "\(timeline.playhead.seconds)")
        r = await revision()
        timeline.mouseMoved(with: mouse(.mouseMoved, point(3, main), .shift))
        check("⇧ aims at every track", timeline.aim?.tracks == [main, over], "\(timeline.aim?.tracks.count ?? -1)")
        HandDrag(self, at: point(3, main), .shift).letGo()
        await result("and cuts them all", r) { spans($0, main) == [[0, 3], [3, 4], [4, 8], [8, 12]] && spans($0, over) == [[2, 3], [3, 5]] }
        press(53, "\u{1b}", [])
        check("Escape puts it away", await until(1) { self.timeline.tool == .select }, "")
        press(11, "b", [])
        _ = await until(1) { self.timeline.tool == .blade }
        try? await Task.sleep(nanoseconds: 350_000_000)
        press(11, "b", [], up: true)
        check("held, it is gone with its key", await until(1) { self.timeline.tool == .select }, "")
        press(11, "b", [])
        press(11, "b", [], up: true)
        _ = await until(1) { self.timeline.tool == .blade }
        try? await Task.sleep(nanoseconds: 100_000_000)
        check("after a tap it stays", timeline.tool == .blade, "")
        press(0, "a", [])
        check("A takes the pointer", await until(1) { self.timeline.tool == .select }, "")
        timeline.mouseExited(with: mouse(.mouseMoved, .zero))

        // ⌘B with something selected elsewhere.
        timeline.select([a])
        _ = try await call("player.seek", ["time": .number(6)])
        _ = await until { self.runtime.player.currentTime == s(6) && self.timeline.playhead == s(6) }
        r = await revision()
        _ = handleKey("cmd+b")
        await result("⌘B away from the selection cuts the clip under the playhead", r) { spans($0, main) == [[0, 4], [4, 6], [6, 8], [8, 12]] }
        _ = try await call("player.seek", ["time": .number(8)])
        _ = await until { self.runtime.player.currentTime == s(8) && self.timeline.playhead == s(8) }
        _ = handleKey("cmd+b")
        check("on a cut it says why it does nothing", await until { self.message?.0.contains("on a cut already") == true }, message?.0 ?? "")

        // A copy, with ⌥ from the start.
        timeline.select([])
        r = await revision()
        if let d = HandDrag(self, clip: a, .option) {
            d.move(to: s(6.5), .track(main), [.option, .control])
            check("⌥ from the start holds a copy", timeline.plan?.note.contains("Copy") == true && clip(timeline.shown, a)?.start == .zero, timeline.plan?.note ?? "no plan")
            check("others make room for it", timeline.shown?.tracks[0].clips.map(\.start.seconds) == [0, 4, 8, 12], told(timeline.shown))
            d.letGo()
            let picked = await until { self.timeline.selection.count == 1 && self.timeline.selection != [a] }
            check("the copy is selected", picked, "")
            await result("the original stays", r) { spans($0, main) == [[0, 4], [4, 8], [8, 12], [12, 16]] && $0.tracks[0].clips[0].id == a }
        }
        r = await revision()
        if let d = HandDrag(self, clip: o, .option) {
            d.move(to: s(6), .track(over), [.option, .control])
            press(53, "\u{1b}", .option)
            check("Escape: no copy", await until(1) { self.timeline.plan == nil && self.timeline.drag == nil }, "")
            check("  and no step", await revision() == r, "")
        }
        if let d = HandDrag(self, clip: o) {
            d.move(to: s(5), .track(main), [.option, .control])
            check("⌥ on the way still means exactly here", clip(timeline.shown, o)?.start == s(5) && timeline.plan?.note.contains("Copy") == false, told(timeline.shown))
            d.cancel()
        }

        // Cut and paste, here and in another version.
        timeline.select([b, o])
        cutClips()
        let gone = await until { let p = await self.currentProject(); return spans(p, main).count == 2 && spans(p, over).isEmpty }
        check("⌘X takes the clips away", gone, told(await currentProject()))
        _ = await until { self.timeline.project?.tracks.first?.clips.count == 2 }
        _ = try await call("player.seek", ["time": .number(0)])
        _ = await until { self.runtime.player.currentTime == .zero && self.timeline.playhead == .zero }
        paste(nil)
        var pasted: Project?
        let whole = await until { pasted = await self.currentProject(); return spans(pasted, main).count == 3 && spans(pasted, over).count == 1 }
        check("⌘V brings them back, each on its own track", whole, told(pasted))
        check("  as far apart as they were", spans(pasted, over).first.map { o in spans(pasted, main).contains { $0[1] - $0[0] == 4 && $0[0] - o[0] == 2 } } == true, told(pasted))
        check("  and selected", await until { self.timeline.selection.count == 2 }, "\(timeline.selection.count)")
        for _ in 0..<2 {
            _ = handleKey("cmd+z")
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        check("two undos: paste and cut", await until { let p = await self.currentProject(); return p?.tracks == start.tracks && self.timeline.project?.tracks == start.tracks }, told(await currentProject()))
        timeline.select([b])
        _ = handleKey("cmd+d")
        await result("⌘D puts a copy behind the clip", nil) { spans($0, main) == [[0, 4], [4, 8], [8, 12], [12, 16]] }

        // Volume and fades.
        func now(_ id: EntityID) async -> Clip? { clip(await currentProject(), id) }
        timeline.select([])
        r = await revision()
        if let p = timeline.soundPoint(b, nil) {
            d = HandDrag(self, at: p)
            d.go(by: 0, 20)
            let shown = clip(timeline.shown, b)?.gainDB ?? 0
            check("the volume line follows the mouse down", shown < -2 && timeline.plan?.label.contains("dB") == true, timeline.plan?.label ?? "no plan")
            check("nothing is applied while it is held", await now(b)?.gainDB == 0, "")
            d.letGo()
            await result("letting go sets the volume", r) { self.clip($0, b)?.gainDB == shown }
            r = await revision()
            d = HandDrag(self, at: p)
            d.go(by: 60, 3)
            check("sideways on the line it is the clip that moves", timeline.plan?.lifted == true, "")
            d.cancel()
            _ = try await call("clip.setAudio", ["ids": .array([.string(b.raw)]), "gainDB": .number(-6)])
            _ = await until { self.clip(self.timeline.project, b)?.gainDB == -6 }
            let q = timeline.soundPoint(b, nil) ?? p
            HandDrag(self, at: q).letGo()
            let e = HandDrag(self, at: q, clicks: 2)
            timeline.mouseUp(with: mouse(.leftMouseUp, q, clicks: 2))
            _ = e
            check("a double click on the line: as recorded", await until { await now(b)?.gainDB == 0 }, "\(await now(b)?.gainDB ?? -1)")
            for _ in 0..<2 {
                _ = handleKey("cmd+z")
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
            _ = await until { self.timeline.project?.tracks == start.tracks }
        }
        for edge in [TrimClip.Edge.start, .end] {
            guard let p = timeline.soundPoint(b, edge) else { continue }
            r = await revision()
            let way: CGFloat = edge == .start ? 1 : -1
            d = HandDrag(self, at: p)
            d.go(by: 46 * way, 0, .control)
            let shown = clip(timeline.shown, b).map { edge == .start ? $0.fadeIn : $0.fadeOut } ?? .zero
            check("a fade \(edge == .start ? "in" : "out") is dragged inward", shown > s(1) && timeline.plan?.label.hasPrefix("Fade") == true, "\(shown.seconds)  \(timeline.plan?.label ?? "")")
            d.go(by: 400 * way, 0, .control)
            check("  no further than half the clip", clip(timeline.shown, b).map { edge == .start ? $0.fadeIn : $0.fadeOut } == s(2), "")
            d.letGo()
            await result("letting go sets the fade", r) { p in self.clip(p, b).map { (edge == .start ? $0.fadeIn : $0.fadeOut) == s(2) && $0.duration == s(4) } == true }
        }
        if let p = timeline.soundPoint(b, .start) {
            r = await revision()
            d = HandDrag(self, at: p)
            d.go(by: 30, 0)
            press(53, "\u{1b}", [])
            _ = await until(1) { self.timeline.drag == nil }
            check("Escape takes a fade back", timeline.shown?.tracks == start.tracks && timeline.plan == nil, "")
            check("  and there is no step", await revision() == r, "")
        }
        // The edge still trims.
        d = HandDrag(self, at: NSPoint(x: timeline.xPosition(s(12)) - 3, y: point(12, main).y))
        d.go(by: -40, 0, .control)
        check("the edge still trims", clip(timeline.shown, c)?.end == s(11), told(timeline.shown))
        d.cancel()
        timeline.select([])
    }

    /// A key let go in the window, or pressed.
    func press(_ code: UInt16, _ text: String, _ keys: NSEvent.ModifierFlags, up: Bool) {
        guard up else { return press(code, text, keys) }
        let e = NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: keys, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0,
                                 context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)
        if let e { NSApp.postEvent(e, atStart: false) }
    }

    #if DEBUG
    func handChecks(_ asset: EntityID, _ part: String?) async throws -> JSONValue {
        var out: [JSONValue] = []
        func check(_ name: String, _ ok: Bool, _ note: String) { out.append(.string((ok ? "ok    " : "FAIL  ") + name + (ok || note.isEmpty ? "" : ": " + note))) }
        func wants(_ p: String) -> Bool { part == nil || part == p }
        if wants("palette") { try await testPalette(check) }
        if wants("shuttle") { try await testShuttle(check) }
        if wants("hands") { try await testHands(asset: asset, check) }
        if wants("blade") { try await testBlade(asset: asset, check) }
        if wants("pastes") { try await testPastes(asset: asset, check) }
        if wants("fine") { try await testFine(asset: asset, check) }
        if wants("held") { try await testHeld(asset: asset, check) }
        if wants("keys") { try await testKeys(asset: asset, check) }
        // Each of these wants the project the whole self-test has by then, so only by name.
        if part == "cards" { try await testPlan(check) }
        if part == "places" { try await testPlaces(check) }
        if part == "drags" { try await testDrags(asset: asset, check) }
        if part == "looks", let app = NSApp.delegate as? AppDelegate { try await testLooks(app, check) }
        if part == "finish", let app = NSApp.delegate as? AppDelegate { try await testFinish(app, check) }
        if part == "films" { try await testFilmsAtOnce(check) }
        if part == "ticks", let file = project?.media.first(where: { $0.id == asset }) { try await testTickBoxes(with: URL(fileURLWithPath: file.path), check) }
        if part == "layers" { try await testLayers(check) }
        if part == "reasons" { try await testReasons(asset: asset, check) }
        if part == "controls" { try await testControls(check) }
        if wants("edits") { try await testEdits(asset: asset, check) }
        if wants("gestures") { try await testGestures(asset: asset, check) }
        if wants("steps") { try await testSteps(asset: asset, check) }
        if wants("leaving") { try await testLeaving(asset: asset, check) }
        return .object(["checks": .array(out)])
    }

    /// `ui.handTest`: the mouse anywhere on the timeline, one event at a time, to look at a gesture half way.
    func handTool() -> Tool {
        let w = AppBox(value: self)
        return Tool("ui.handTest", .manage, "Move and press the mouse on the timeline like a person, to look at a gesture half way with ui.screenshot. The place is a time on a track, or a part of a clip. `check` runs this part of ui.selfTest alone, on the open project: it empties its timeline first.", [
            Parameter("do", .oneOf(["move", "down", "drag", "up", "cancel", "leave", "state", "check"]), "One event; state only looks"),
            Parameter("asset", .string, "A video with sound of 20 s or more, for check"), 
            Parameter("time", .number, "Seconds"), Parameter("track", .string, "A track"),
            Parameter("height", .number, "0 the top of the track, 1 its bottom, beyond that outside it; default 0.5"),
            Parameter("clip", .string, "A clip, for part"), Parameter("part", .oneOf(["volume", "fadeIn", "fadeOut", "name", "line", "markIn", "markOut", "lane", "hands", "blade", "pastes", "fine", "held", "keys", "edits", "gestures", "steps", "cards", "places", "drags", "controls", "looks", "finish", "films", "ticks", "layers", "reasons", "leaving", "shuttle", "palette"]), "For check, which checks. Else a handle of the clip, the track's name or the line under it, a mark, or the lane of markers"),
            Parameter("dx", .number, "Points from there"), Parameter("dy", .number, "Points from there"),
            Parameter("keys", .array(.string), "Held keys: cmd, alt, ctrl, shift"),
        ]) { _, args in
            let what = try args.string("do") ?? "move", time = try args.double("time") ?? 0, track = try args.string("track"), height = try args.double("height") ?? 0.5
            if what == "check" {
                let me = w.value, asset = EntityID(try args.requiredString("asset")), part = try args.string("part")
                return try await EditContext.$current.withValue(EditContext(author: .person)) {
                    try await me.handChecks(asset, part)
                }
            }
            let clip = try args.string("clip"), part = try args.string("part"), dx = try args.double("dx") ?? 0, dy = try args.double("dy") ?? 0, keys = try args.strings("keys") ?? []
            return await MainActor.run {
                let me = w.value, t = me.timeline
                var flags: NSEvent.ModifierFlags = []
                for k in keys { flags.formUnion(["cmd": .command, "alt": .option, "ctrl": .control, "shift": .shift][k] ?? []) }
                var p = NSPoint(x: t.xPosition(Time(seconds: time)), y: t.rulerY)
                if let track, let r = t.rows.first(where: { $0.track.id.raw == track }) { p.y = r.y + r.height * height }
                if let clip, let at = t.soundPoint(EntityID(clip), part == "fadeIn" ? .start : part == "fadeOut" ? .end : nil) { p = at }
                switch part {
                case "name": p.x = t.visibleRect.minX + 60
                case "line": if let track, let at = t.linePoint(EntityID(track)) { p = at }
                case "markIn", "markOut": if let at = t.markPoint(part == "markIn" ? .start : .end) { p = at }
                case "lane": p.y = t.laneY
                default: break
                }
                p.x += dx
                p.y += dy
                switch what {
                case "down": me.held?.cancel(); me.held = HandDrag(me, at: p, flags)
                case "drag": me.held?.go(p, flags)
                case "up": me.held?.letGo(); me.held = nil
                case "cancel": me.held?.cancel(); me.held = nil
                case "state": break
                case "leave": t.mouseExited(with: me.mouse(.mouseMoved, p))
                default: t.mouseMoved(with: me.mouse(.mouseMoved, p, flags))
                }
                return .object(["says": .string([t.plan?.label, t.plan?.note, t.plan?.cost].compactMap { $0 }.joined(separator: "  ")), "box": .array((t.boxed ?? []).sorted().map { .string($0.raw) }), "blade": t.aim.map { .number($0.time.seconds) } ?? .null, "message": .string(me.message?.0 ?? ""), "pair": me.playerView.pair.says.map { .array($0.map { .string($0) }) } ?? .null])
            }
        }
    }
    #endif
}
