import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The self-test's part on what the blade shows and leaves alone, a copy
/// taken anywhere on a clip, and pastes one after another.
extension MainWindowController {
    private func s(_ x: Double) -> Time { Time(seconds: x) }

    private func told(_ p: Project?) -> String {
        (p?.tracks ?? []).map { t in "\(t.name): " + t.clips.map { "\($0.start.seconds)-\($0.end.seconds)" }.joined(separator: ", ") }.joined(separator: " | ")
    }

    private func steps() async -> Int { await runtime.editor.session?.revision ?? 0 }

    /// Undoes until the project is `start` again, in the window too.
    private func back(to start: Project, _ most: Int = 1) async -> Bool {
        for _ in 0..<most {
            if await currentProject()?.tracks == start.tracks { break }
            let from = await steps()
            _ = handleKey("cmd+z")
            _ = await until { await self.steps() != from }
        }
        return await until { let p = await self.currentProject(); return p?.tracks == start.tracks && self.timeline.project?.tracks == start.tracks }
    }

    func testBlade(asset: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        defer { timeline.tool = .select }
        guard let (main, over, a, b, c, o, _) = try await stage(asset) else { return check("a timeline for the blade", false, "") }
        func point(_ t: Double, _ track: EntityID, _ dx: CGFloat = 0) -> NSPoint { timeline.point(at: s(t), track: track).map { NSPoint(x: $0.x + dx, y: $0.y) } ?? .zero }
        func hover(_ p: NSPoint) { timeline.mouseMoved(with: mouse(.mouseMoved, p)) }
        func click(_ p: NSPoint) { HandDrag(self, at: p).letGo() }
        // The title is dark: what the film shows there is not what the clip under it shows.
        _ = try await call("look.create", ["name": .string("Night"), "id": .string("night"), "exposure": .number(-100), "brightness": .number(-100)])
        _ = try await call("look.assign", ["look": .string("night"), "clips": .array([.string(o.raw)])])
        guard let start = await currentProject() else { return }
        _ = await until { self.timeline.project?.tracks == start.tracks }
        _ = try await call("player.seek", ["time": .number(0)])
        _ = await until { self.runtime.player.currentTime == .zero && self.runtime.player.built?.duration == start.duration }
        timeline.tool = .blade

        // The frame it would cut, with what lies over it.
        for (name, track) in [("the main track", main), ("the title over it", over)] {
            let last = playerView.stillImage
            hover(point(1, main))
            _ = await until { self.playerView.stillImage != nil && self.playerView.stillImage !== last }
            let before = playerView.stillImage
            hover(point(3, track))
            _ = await until { self.playerView.stillImage != nil && self.playerView.stillImage !== before }
            guard let built = runtime.player.built else { return check("a film", false, "") }
            let film = try await FrameCapture.timelineFrame(built, at: s(3), maxWidth: 320)
            let off = Self.difference(playerView.stillImage, film), other = Self.difference(before, film)
            check("the blade over \(name) shows the film there", off < 2 && other > 4, "off by \(off), another frame by \(other)")
        }
        check("  and the playhead stays", runtime.player.currentTime == .zero, "")

        // Play with the mouse still: the picture is the film's, every time.
        for round in 1...3 {
            hover(point(5 + Double(round) * 0.5, main))
            // The third time the frame is still on its way.
            let shown = round == 3 ? true : await until { self.playerView.stillImage != nil }
            press(49, " ", [])
            let plays = await until { self.runtime.player.isPlaying }, from = runtime.player.currentTime
            let clear = await until(1) { self.playerView.stillImage == nil }
            try? await Task.sleep(nanoseconds: 500_000_000)
            check("playing under the blade, time \(round): the picture follows the playhead", shown && plays && clear && playerView.stillImage == nil && runtime.player.currentTime > from + s(0.2),
                  "shown \(shown), plays \(plays), covered \(playerView.stillImage != nil), \(from.seconds) to \(runtime.player.currentTime.seconds)")
            press(49, " ", [])
            _ = await until { !self.runtime.player.isPlaying }
        }
        timeline.mouseExited(with: mouse(.mouseMoved, .zero))
        check("when the mouse leaves, the playhead's frame is back", await until { self.playerView.stillImage == nil || !self.previewShown }, "")

        // Nothing but cuts.
        var took: [String] = []
        for r in timeline.rows {
            for x in stride(from: timeline.xPosition(.zero), to: timeline.xPosition(s(13)), by: 2) {
                for y in stride(from: r.y + 1, to: r.y + r.height, by: 4) where timeline.edge(at: NSPoint(x: x, y: y)) != nil || timeline.soundHandle(at: NSPoint(x: x, y: y)) != nil { took.append("\(x),\(y)") }
            }
        }
        check("the blade takes no edge and no sound handle", took.isEmpty, "\(took.count) places")
        for (t, track, dx) in [(5.0, over, CGFloat(3)), (2, over, -3), (12, main, 3)] {
            let r = await steps(), p = point(t, track, dx)
            hover(p)
            let arrow = NSCursor.current == .arrow
            let d = HandDrag(self, at: p)
            d.go(by: dx > 0 ? -40 : 40, 0, .control)
            let box = timeline.boxed != nil && timeline.plan == nil
            d.letGo()
            try? await Task.sleep(nanoseconds: 250_000_000)
            let now = await currentProject()
            check("pressed beside an edge at \(t) s it draws a box and changes nothing", await steps() == r && now?.tracks == start.tracks && box && arrow, "arrow \(arrow), box \(box), \(told(now))")
        }
        click(point(7, over))
        check("a click on nothing moves the playhead", timeline.playhead == s(7) && timeline.selection.isEmpty, "\(timeline.playhead.seconds)")

        // One cut in one place. The title starts at 2 s, and pulls.
        for (name, p, wait) in [("slow", point(2, main, 5), true), ("fast", point(6.5, main), false), ("slow at the playhead", point(7, main, -4), true)] {
            let r = await steps()
            for _ in 0..<3 {
                click(p)
                if wait { try? await Task.sleep(nanoseconds: 350_000_000) }
            }
            _ = await until { self.timeline.project?.tracks.first { $0.id == main }?.clips.count == 4 }
            try? await Task.sleep(nanoseconds: 250_000_000)
            let now = await currentProject(), made = await steps() - r
            check("three clicks in one place, \(name): one cut, one step", now?.tracks.first { $0.id == main }?.clips.count == 4 && made == 1, "\(made) steps, \(told(now))")
            hover(p)
            check("  and no cut is offered there", timeline.aim == nil && NSCursor.current == .arrow, "\(timeline.aim?.time.seconds ?? -1)")
            check("  one undo", await back(to: start), told(await currentProject()))
        }

        // Held, and the key let go in another app.
        timeline.tool = .select
        press(11, "b", [])
        _ = await until(1) { self.timeline.tool == .blade }
        windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        check("a held blade is put away with the window", timeline.tool == .select && timeline.aim == nil && timeline.hovering == nil, "")
        press(11, "b", [], up: true)
        try? await Task.sleep(nanoseconds: 100_000_000)
        timeline.tool = .select

        // ⌥ takes a copy wherever the clip is taken.
        let bar = timeline.rows.first { $0.track.id == main }!
        for (name, p) in [("name", NSPoint(x: timeline.xPosition(s(5)), y: bar.y + 8)), ("middle", point(5, main)), ("volume line", timeline.soundPoint(b, nil)), ("fade handle", timeline.soundPoint(b, .start)), ("other fade handle", timeline.soundPoint(b, .end))] {
            guard let p else { check("a \(name) to take", false, ""); continue }
            let r = await steps(), d = HandDrag(self, at: p, .option)
            d.go(by: 200, 0, [.option, .control])
            check("⌥ on the \(name) holds a copy", timeline.plan?.note.contains("Copy") == true, timeline.plan?.note ?? "no plan")
            d.letGo()
            _ = await until { await self.currentProject()?.tracks.first { $0.id == main }?.clips.count == 4 }
            let now = await currentProject(), on = now?.tracks.first { $0.id == main }?.clips ?? [], was = clip(start, b)
            check("  and the original stays as it was", on.count == 4 && was != nil && clip(now, b) == was && clip(now, a) == clip(start, a), told(now))
            _ = await until { self.timeline.plan == nil }
            let made = await steps() - r, undone = await back(to: start)
            check("  in one step", made == 1 && undone, "\(made)")
        }

        // Refused, a copy hangs at the mouse as a clip does.
        _ = try await call("track.set", ["id": .string(over.raw), "locked": .bool(true)])
        _ = await until { self.timeline.project?.tracks.last?.locked == true }
        for (name, keys) in [("clip", NSEvent.ModifierFlags.control), ("copy", [.option, .control])] {
            guard let d = HandDrag(self, clip: c, keys) else { continue }
            d.move(to: s(2.5), .track(over), keys)
            let h = timeline.plan?.hand ?? []
            check("a \(name) over a locked track is held at the mouse", timeline.plan?.refused == over && h.count == 1 && abs((h.first?.clip.start.seconds ?? -9) - 2.5) < 0.1 && h.first?.track == over, "\(h.map(\.clip.start.seconds))")
            d.cancel()
        }
        _ = await back(to: start)

        // No steps that change nothing, and no clips that are gone.
        if let p = timeline.soundPoint(b, nil) {
            let r = await steps(), d = HandDrag(self, at: p)
            d.go(by: 0, 20)
            d.go(by: 0, -20)
            d.letGo()
            try? await Task.sleep(nanoseconds: 250_000_000)
            check("a volume line put back makes no step", await steps() == r, "")
        }
        let d = HandDrag(self, at: NSPoint(x: timeline.xPosition(s(3)), y: point(0, main).y + 60))
        d.go(point(5, main))
        _ = try await call("clip.remove", ["ids": .array([.string(b.raw)])])
        _ = await until { self.clip(self.timeline.project, b) == nil }
        d.letGo()
        check("a box picks only clips that are still there", !timeline.selection.contains(b), "\(timeline.selection.count)")
        _ = await back(to: start)
    }

    func testPastes(asset: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        let before = timelineSettings
        defer {
            try? runtime.editor.settings.update { $0.timeline = before }
            dragSettingsChanged()
        }
        guard let (main, over, a, b, _, o, _) = try await stage(asset) else { return check("a timeline to paste on", false, "") }
        func made(_ r: JSONValue) -> EntityID { EntityID(r["applied"]?.arrayValue?.first?["args"]?["id"]?.stringValue ?? "") }
        let music = made(try await call("track.add", ["kind": .string("audio"), "name": .string("Music")]))
        let m = made(try await call("clip.add", ["asset": .string(asset.raw), "track": .string(music.raw), "start": .number(1), "sourceStart": .number(5), "sourceDuration": .number(3)]))
        // A second one on each, where the first paste does not reach.
        let o2 = made(try await call("clip.add", ["asset": .string(asset.raw), "track": .string(over.raw), "start": .number(8), "sourceStart": .number(5), "sourceDuration": .number(2)]))
        let m2 = made(try await call("clip.add", ["asset": .string(asset.raw), "track": .string(music.raw), "start": .number(8), "sourceStart": .number(5), "sourceDuration": .number(2)]))
        guard let start = await currentProject() else { return }
        _ = await until { self.timeline.project?.tracks == start.tracks }
        func seek(_ t: Double) async throws {
            // An undo before it takes the playhead along, and that must be over: the last seek wins.
            _ = await until(1) { self.timeline.pendingSeek == nil && self.pastes.allSatisfy { !$0.there } }
            _ = try await call("player.seek", ["time": .number(t)])
            _ = await until { self.runtime.player.currentTime == s(t) && self.timeline.playhead == s(t) }
        }
        /// What is on the track from `t` on that was not there.
        func new(_ p: Project?, _ track: EntityID) -> [Clip] { p?.tracks.first { $0.id == track }?.clips.filter { clip(start, $0.id) == nil } ?? [] }
        func isRow(_ c: [Clip]) -> Bool { zip(c, c.dropFirst()).allSatisfy { $0.end == $1.start } }

        for mode in Landing.Mode.allCases {
            try runtime.editor.settings.update { $0.timeline.landing = mode }
            for (name, track, x, y) in [("main track", main, a, b), ("title track", over, o, o2), ("sound track", music, m, m2)] {
                // In the middle of a clip of the film, and of the one on that track.
                let t = track == main ? 4.0 : 3.0
                timeline.select([x])
                copy(nil)
                try await seek(t)
                // As fast as the key repeats.
                for _ in 0..<3 { paste(nil) }
                _ = await until { new(await self.currentProject(), track).count == 3 }
                _ = await until { self.timeline.selection.count == 1 && self.timeline.playhead == new(self.timeline.project, track).last?.end }
                let p = await currentProject(), row = new(p, track)
                check("⌘V three times on the \(name), \(mode.rawValue): a row from the playhead", row.count == 3 && isRow(row) && row.first?.start == s(t), told(p))
                check("  the playhead is at its end, with the last one selected", timeline.playhead == row.last?.end && timeline.selection == Set(row.suffix(1).map(\.id)), "\(timeline.playhead.seconds) of \(row.last?.end.seconds ?? -1), \(timeline.selection.count)")
                var heads: [Double] = []
                for n in [2, 1, 0] {
                    _ = handleKey("cmd+z")
                    _ = await until { new(self.timeline.project, track).count == n }
                    _ = await until(1) { self.timeline.playhead == (new(self.timeline.project, track).last?.end ?? s(t)) }
                    heads.append(timeline.playhead.seconds)
                }
                let undone = await currentProject()
                check("  undo takes back one at a time, and the playhead", undone?.tracks == start.tracks && heads == [row.dropFirst().first?.end.seconds, row.first?.end.seconds, t], "\(heads)")
                // One and then another.
                for k in [x, y] {
                    timeline.select([k])
                    copy(nil)
                    let had = new(await currentProject(), track).count
                    paste(nil)
                    _ = await until { new(self.timeline.project, track).count == had + 1 && self.timeline.playhead == new(self.timeline.project, track).last?.end }
                }
                let q = await currentProject(), two = new(q, track)
                check("  two different ones come in that order", two.count == 2 && isRow(two) && two.map(\.duration) == [clip(start, x)?.duration, clip(start, y)?.duration] && two.first?.start == s(t), told(q))
                check("  and go again", await back(to: start, 2), told(await currentProject()))
            }
        }
        try runtime.editor.settings.update { $0.timeline.landing = .makeRoom }
        timeline.select([o])
        try await seek(1)
        for _ in 0..<3 { _ = handleKey("cmd+d") }
        _ = await until { new(await self.currentProject(), over).count == 3 }
        let p = await currentProject(), row = new(p, over)
        check("⌘D goes on from its copies, and the playhead stays", row.count == 3 && isRow(row) && row.first?.start == s(5) && timeline.playhead == s(1), told(p))
        _ = await back(to: start, 3)

        // A failed edit fails the tool.
        timeline.select([o])
        copy(nil)
        _ = try await call("track.set", ["id": .string(over.raw), "locked": .bool(true)])
        _ = await until { self.timeline.project?.tracks.first { $0.id == over }?.locked == true }
        var why = ""
        do { _ = try await uiTools.first { $0.name == "ui.paste" }?.call(runtime.editor, arguments: .object([:])) } catch { why = "\(error)" }
        check("ui.paste fails where nothing can go", why.contains("locked"), why)
        _ = await back(to: start)

        // A look that is another one here.
        let look = made(try await call("look.create", ["name": .string("Warm"), "contrast": .number(10)]))
        _ = try await call("look.assign", ["look": .string(look.raw), "clips": .array([.string(o.raw)])])
        _ = await until { self.clip(self.timeline.project, o)?.look == look }
        timeline.select([o])
        copy(nil)
        _ = try await call("version.add", ["name": .string("Short")])
        _ = try await call("look.update", ["id": .string(look.raw), "contrast": .number(40)])
        _ = await until { self.project?.looks.first { $0.id == look }?.contrast == 40 }
        paste(nil)
        check("a look that differs in this version is named", await until { self.message?.0 == "Warm looks different in this version" }, message?.0 ?? "")
    }

    /// How far two pictures are apart, 0 to 255, looked at small.
    private static func difference(_ a: CGImage?, _ b: CGImage?) -> Double {
        func small(_ i: CGImage?) -> [UInt8] {
            var out = [UInt8](repeating: 0, count: 48 * 48 * 4)
            guard let i, let c = CGContext(data: &out, width: 48, height: 48, bitsPerComponent: 8, bytesPerRow: 48 * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
            c.interpolationQuality = .medium
            c.draw(i, in: CGRect(x: 0, y: 0, width: 48, height: 48))
            return out
        }
        let x = small(a), y = small(b)
        guard !x.isEmpty, x.count == y.count else { return 255 }
        return zip(x, y).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(x.count)
    }
}
