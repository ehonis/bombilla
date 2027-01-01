import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The self-test's part on what is shown while something is held and what a
/// key takes away: the pair of frames from the first move to the drop, marks
/// that are out of view or from another film, solo and the order of tracks.
extension MainWindowController {
    func testHeld(asset: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        let before = timelineSettings
        var away: [URL] = []
        defer {
            timeline.markedRange = nil
            go(to: .edit)
            try? runtime.editor.settings.update { $0.timeline = before }
            dragSettingsChanged()
            for u in away { try? FileManager.default.trashItem(at: u, resultingItemURL: nil) }
        }
        try runtime.editor.settings.update { $0.timeline = .init() }
        go(to: .edit)
        guard let (main, over, a, b, c, o, start) = try await stage(asset) else { return check("a timeline to work on", false, "") }
        func s(_ x: Double) -> Time { Time(seconds: x) }
        func made(_ r: JSONValue) -> EntityID { EntityID(r["applied"]?.arrayValue?.first?["args"]?["id"]?.stringValue ?? "") }
        func steps() async -> Int { await runtime.editor.session?.revision ?? 0 }
        func pause(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
        func pair() -> Bool { playerView.pair.says != nil }
        func seek(_ t: Double) async throws {
            _ = try await call("player.seek", ["time": .number(t)])
            _ = await until { self.runtime.player.currentTime == s(t) && self.timeline.playhead == s(t) }
        }
        /// Undoes until the film is as it was.
        func back(to p: Project) async {
            for _ in 0..<12 {
                if await currentProject()?.tracks == p.tracks { break }
                _ = try? await call("history.undo", [:])
            }
            _ = await until { self.timeline.project?.tracks == p.tracks && self.timeline.plan == nil }
        }
        /// Shown all the while, with the mouse still.
        func stays(_ ms: Int) async -> Bool {
            for _ in 0..<(ms / 40) {
                if !pair() || !previewShown { return false }
                await pause(40)
            }
            return true
        }
        let y = timeline.point(at: .zero, track: main)?.y ?? 0
        try await seek(5)

        // The same thing again, right after the last one: what ends that one does not end this.
        let ways: [(name: String, keys: NSEvent.ModifierFlags, at: () -> NSPoint)] = [
            ("slip", [.command, .option], { self.timeline.point(at: s(6), track: main) ?? .zero }),
            ("slide", [.command, .shift, .control], { self.timeline.point(at: s(6), track: main) ?? .zero }),
            ("roll", [.command, .control], { NSPoint(x: self.timeline.xPosition(self.clip(self.timeline.project, b)?.start ?? .zero) - 3, y: y) }),
        ]
        for w in ways {
            var lost: [String] = []
            var d = HandDrag(self, at: w.at(), w.keys)
            d.go(by: 12, 0, w.keys)
            if !(await until { pair() }) { lost.append("the first") }
            for ms in [100, 200, 300] as [UInt64] {
                d.letGo()
                await pause(ms)
                d = HandDrag(self, at: w.at(), w.keys)
                d.go(by: 8, 0, w.keys)
                let came = await until { pair() && self.previewShown }, kept = await stays(700)
                if !came || !kept { lost.append("after \(ms) ms: came \(came), stayed \(kept)") }
            }
            d.letGo()
            check("a \(w.name) right after another keeps its two frames while it is held", lost.isEmpty, lost.joined(separator: "; "))
            check("  and they go when it is let go", await until(2) { !pair() && !self.previewShown }, "")
            await back(to: start)
        }

        // Space with the clip in the hand: the film is what is seen.
        for w in ways {
            try await seek(1)
            let d = HandDrag(self, at: w.at(), w.keys)
            d.go(by: 12, 0, w.keys)
            let first = await until { pair() }
            press(49, " ", [])
            let runs = await until { self.runtime.player.isPlaying && !pair() }
            var clear = true
            for _ in 0..<6 {
                d.go(by: 1, 0, w.keys)
                await pause(40)
                if !runtime.player.isPlaying || pair() || playerView.stillImage != nil { clear = false }
            }
            press(49, " ", [])
            let again = await until { !self.runtime.player.isPlaying && pair() }
            check("Space in a \(w.name) plays the film, not its frames", first && runs && clear, "shown \(first), playing \(runs), clear \(clear)")
            check("  which are back when it stops", again, "")
            press(53, "\u{1b}", w.keys)
            check("  and gone with Escape", await until(1) { self.timeline.drag == nil && !pair() }, "")
            await back(to: start)
        }

        // Another place, with a slip in the hand.
        if let d = HandDrag(self, clip: b, [.command, .option]) {
            d.go(by: 12, 0, [.command, .option])
            let first = await until { pair() }
            go(to: .color)
            check("a slip's frames stay in Edit", first && !pair() && !playerView.overlay.covered, "")
            d.letGo()
            go(to: .edit)
            await back(to: start)
        }

        // The last picture of a slider comes after it was let go: over nothing, then over the one before.
        try await seek(3)
        if var p = await currentProject(), let (k, i) = try? p.locate(clip: a) {
            for (way, scale) in [("with none before it", 0.5), ("after another", 0.6)] {
                if way == "after another" {
                    preview(p)
                    _ = await until { self.previewShown }
                }
                p.tracks[k].clips[i].transform.scale = scale
                preview(p)
                // It is being made by now.
                await pause(5)
                endPreview()
                await previewThrough()
                let came = previewShown
                check("a slider's picture that comes after it was let go (\(way)) goes away again", await until(2) { !self.previewShown && self.playerView.stillImage == nil } && came, "came \(came)")
            }
        }

        // ⌘ up beside a still picture: that one has no frame of its own to show.
        let png = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-held-\(UUID().uuidString).png")
        away.append(png)
        let img = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { r in NSColor.systemTeal.setFill(); r.fill(); return true }
        if let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) { try rep.representation(using: .png, properties: [:])?.write(to: png) }
        if let still = try await call("media.import", ["paths": .array([.string(png.path)])])["added"]?.arrayValue?.first?["id"]?.stringValue {
            _ = try await call("clip.add", ["asset": .string(still), "track": .string(main.raw), "start": .number(12), "sourceDuration": .number(3)])
            _ = await until { self.timeline.project?.tracks.first { $0.id == main }?.clips.count == 4 }
            let d = HandDrag(self, at: NSPoint(x: timeline.xPosition(s(12)) + 3, y: y), .command)
            d.go(by: 16, 0, [.command, .control])
            let first = await until { pair() }
            d.go(by: 0, 0, .control)
            let gone = await until(1) { !pair() }
            await pause(300)
            check("⌘ up beside a still picture: its two frames are gone", first && gone && !pair(), "shown \(first), gone \(gone)")
            d.cancel()
            await back(to: start)
        } else { check("a still picture to work with", false, "") }

        // The outline of what is selected has nothing to lie on.
        try await seek(3)
        timeline.select([o])
        let overlay = playerView.overlay
        let lined = await until { !overlay.outlines.isEmpty }
        if let d = HandDrag(self, clip: o, [.command, .option]) {
            d.go(by: 12, 0, [.command, .option])
            let shown = await until { pair() }, middle = overlay.superview?.convert(NSPoint(x: overlay.bounds.midX, y: overlay.bounds.midY), from: overlay) ?? .zero
            check("no outline and no handles over the two frames", lined && shown && overlay.outlines.isEmpty && overlay.hitTest(middle) == nil, "before \(lined), shown \(shown), now \(overlay.outlines.count)")
            d.letGo()
            check("  they are back after the drop", await until { !pair() && !overlay.outlines.isEmpty }, "")
        }
        if let d = HandDrag(self, clip: o, [.command, .option]) {
            d.go(by: 12, 0, [.command, .option])
            _ = await until { pair() }
            press(53, "\u{1b}", [.command, .option])
            check("  and after Escape", await until { !pair() && !overlay.outlines.isEmpty }, "")
        }
        await back(to: start)

        // A title is seen on its footage.
        try await seek(6)
        await addLayer("text", [:])
        window?.makeFirstResponder(nil)
        if let t = timeline.selection.first, let p = await currentProject(), let (k, _) = try? p.locate(clip: t), let title = clip(p, t) {
            let track = p.tracks[k].id
            _ = await until { self.runtime.player.built?.duration == p.duration && self.timeline.rows.contains { $0.track.id == track } }
            if let d = HandDrag(self, clip: t, [.command, .shift, .control]) {
                d.go(by: 20, 0, [.command, .shift, .control])
                let shown = await until { pair() }, at = clip(timeline.shown, t)?.start ?? title.start
                let film = try? await FrameCapture.timelineFrame(runtime.media.composition(for: timeline.shown ?? p, preview: runtime.player.previewMode), at: at, maxWidth: 480)
                let apart = Self.difference(playerView.pair.shown[0], film)
                check("a title that slides is seen on the film under it", shown && film != nil && apart < 8, "shown \(shown), \(apart) apart")
                d.cancel()
            }

            // Solo, turned on by an agent where the header has no button for it.
            check("a title's track has no headphones at rest", timeline.headerButtonPoint(track, .solo) == nil, "")
            func menu() -> NSMenu? { timeline.linePoint(track).flatMap { timeline.menu(for: mouse(.rightMouseDown, NSPoint(x: $0.x, y: $0.y - 20))) } }
            for way in ["a click", "its menu"] {
                _ = try await call("track.set", ["id": .string(track.raw), "solo": .bool(true)])
                let lit = await until { self.timeline.headerButtonPoint(track, .solo) != nil }
                if way == "a click" { if let q = timeline.headerButtonPoint(track, .solo) { HandDrag(self, at: q).letGo() } }
                else if let i = menu()?.items.first(where: { $0.title == "Stop Solo" }), let act = i.action { NSApp.sendAction(act, to: i.target, from: i) }
                check("a soloed title's track shows it, and \(way) turns it off", await until { lit && self.timeline.project?.soloed == nil && self.timeline.headerButtonPoint(track, .solo) == nil }, "lit \(lit)")
            }
        } else { check("a title to work with", false, "") }
        await back(to: start)

        // The same rows after a drag. In the file a sound track lies between the two that are beside each other here.
        _ = try await call("track.add", ["kind": .string("audio"), "name": .string("Low")])
        let top = made(try await call("track.add", ["kind": .string("overlay"), "name": .string("Top")]))
        _ = await until { self.timeline.rows.first?.track.id == top }
        var r = await steps()
        let order = await currentProject()?.tracks.map(\.id)
        for way in [6.0, -6.0] {
            guard let q = timeline.linePoint(top) else { break }
            let d = HandDrag(self, at: NSPoint(x: q.x, y: q.y - 40))
            d.go(by: 0, way)
            d.letGo()
            await pause(200)
        }
        let same = await currentProject()?.tracks.map(\.id) == order
        let moved = await steps() - r
        check("a track held and put back where it was is no step", moved == 0 && same, "\(moved) steps")
        await back(to: start)

        // Marks out of view. 400 points are a second, so the end of the film is some way off.
        timeline.markedRange = (s(1), s(2))
        timeline.pixelsPerSecond = 400
        timeline.scrollView?.contentView.scroll(to: NSPoint(x: 8 * 400, y: 0))
        timeline.select([c])
        r = await steps()
        press(51, "\u{7f}", [])
        let took = await until { self.clip(await self.currentProject(), c) == nil && self.timeline.selection.isEmpty }
        timeline.scrollView?.contentView.scroll(to: NSPoint(x: 4 * 400, y: 0))
        press(51, "\u{7f}", [])
        let said = await until { self.message?.0.hasPrefix("Nothing was cut") == true }
        await pause(200)
        var n = await steps() - r
        check("Delete twice takes the clip, and not the marked range out of view", took && said && n == 1 && timeline.markedRange != nil, "took \(took), \(n) steps, \(message?.0 ?? "")")
        toast.button?.1()
        check("  the range can be brought into view", timeline.markedRange.map(timeline.sees) == true, "")
        r = await steps()
        press(51, "\u{7f}", [])
        let told = await until { self.message?.0 == "Cut 1.00 to 2.00 from every track" }, long = await currentProject()?.duration.seconds ?? 0
        n = await steps() - r
        check("  where Delete cuts it and says so", told && n == 1 && long == 7 && timeline.markedRange == nil, "\(message?.0 ?? ""), \(n) steps, \(long) s")
        press(6, "z", .command)
        check("  one undo brings it back", await until { await self.currentProject()?.duration == s(8) }, "")
        await back(to: start)

        // A key that takes a clip that is out of view goes there first.
        timeline.pixelsPerSecond = 400
        timeline.scrollView?.contentView.scroll(to: .zero)
        timeline.select([c])
        press(51, "\u{7f}", [])
        _ = await until { self.clip(await self.currentProject(), c) == nil }
        check("Delete goes to the clip it takes", timeline.visibleTimes.start <= s(8) && timeline.visibleTimes.end > s(8), "\(timeline.visibleTimes.start.seconds) to \(timeline.visibleTimes.end.seconds)")
        await back(to: start)
        timeline.zoomToFit()

        // An agent that selects nothing leaves the marks.
        timeline.select([])
        timeline.markedRange = (s(1), s(2))
        _ = try await call("ui.select", ["ids": .array([])])
        check("ui.select with nothing leaves the marks", timeline.markedRange != nil, "")

        // Marks are of one version of one film.
        func none(_ where_: String) async {
            let n = await steps(), gone = await until(1) { self.timeline.markedRange == nil }
            timeline.select([])
            press(51, "\u{7f}", [])
            await pause(250)
            let more = await steps() - n
            check("\(where_) starts without marks, and Delete cuts nothing", gone && more == 0, "gone \(gone), \(more) steps")
        }
        _ = try await call("version.add", ["name": .string("Held")])
        _ = await until { self.project?.version == self.timeline.project?.version && self.project?.versions.contains { $0.name == "Held" } == true }
        await none("another version")
        if let url = await runtime.editor.session?.url {
            timeline.markedRange = (s(1), s(2))
            let other = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-held-\(UUID().uuidString).bombilla")
            away.append(other)
            _ = try await call("project.close", [:])
            _ = try await call("project.create", ["path": .string(other.path), "name": .string("Held"), "width": .number(1080), "height": .number(1920), "frameRate": .number(30)])
            _ = await until { self.project?.name == "Held" }
            let clear = timeline.markedRange == nil
            _ = try await call("project.close", [:])
            _ = try await call("project.open", ["path": .string(url.path)])
            _ = await until(10) { self.project?.id == start.id && self.timeline.project?.duration == start.duration }
            check("another project has no marks either", clear, "")
            await none("a project opened again")
        }
        _ = (a, over)
    }
}
