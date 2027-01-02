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
        for gain in [0, -0.4, 0.24] {
            if gain != 0 { _ = try await call("clip.setAudio", ["ids": .array([.string(b.raw)]), "gainDB": .number(gain)]) }
            _ = await until { self.clip(self.timeline.project, b)?.gainDB == gain }
            guard let p = timeline.soundPoint(b, nil) else { check("a volume line to take", false, ""); continue }
            let r = await steps(), d = HandDrag(self, at: p)
            d.go(by: 0, 20)
            d.go(by: 0, -20)
            d.letGo()
            try? await Task.sleep(nanoseconds: 250_000_000)
            let now = clip(await currentProject(), b)?.gainDB
            check("a volume line at \(gain) dB put back makes no step", await steps() == r && now == gain, "\(now ?? -99)")
        }
        _ = await back(to: start, 2)
        let d = HandDrag(self, at: NSPoint(x: timeline.xPosition(s(3)), y: point(0, main).y + 60))
        d.go(point(5, main))
        _ = try await call("clip.remove", ["ids": .array([.string(b.raw)])])
        _ = await until { self.clip(self.timeline.project, b) == nil }
        d.letGo()
        check("a box picks only clips that are still there", !timeline.selection.contains(b), "\(timeline.selection.count)")
        _ = await back(to: start)
        try await testLostFile(asset: asset, start, main, over, hover: { hover(point($0, $1)) }, check)
    }

    /// The blade over clips whose file is gone: the film as the player has it
    /// without them, and past the end of that no picture, never one of another clip.
    private func testLostFile(asset: EntityID, _ start: Project, _ main: EntityID, _ over: EntityID, hover: (Double, EntityID) -> Void, _ check: (String, Bool, String) -> Void) async throws {
        let fm = FileManager.default, file = fm.temporaryDirectory.appendingPathComponent("bombilla-uitest-\(UUID().uuidString).mov"), away = file.appendingPathExtension("away")
        defer { for u in [file, away] { try? fm.removeItem(at: u) } }
        try fm.copyItem(atPath: try start.asset(asset).path, toPath: file.path)
        try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        let from = await steps()
        guard let own = try await call("media.import", ["paths": .array([.string(file.path)])])["added"]?.arrayValue?.first?["id"]?.stringValue.map({ EntityID($0) }) else { return check("a file to lose", false, "") }
        // Over the film, in the middle of it, and at its end.
        for (a, track, at, length) in [(own, over, 8.0, 2.0), (own, main, 12, 3), (asset, main, 15, 2), (own, main, 17, 3)] {
            _ = try await call("clip.add", ["asset": .string(a.raw), "track": .string(track.raw), "start": .number(at), "sourceStart": .number(8), "sourceDuration": .number(length)])
        }
        guard let whole = await currentProject() else { return }
        var rest = whole
        for i in rest.tracks.indices { rest.tracks[i].clips.removeAll { $0.asset == own } }
        func film(_ p: Project, _ t: Double) async -> CGImage? {
            guard let built = try? await runtime.media.composition(for: p, preview: runtime.player.previewMode) else { return nil }
            return try? await FrameCapture.timelineFrame(built, at: s(t), maxWidth: 320)
        }
        func settled() async -> Bool { await until { self.timeline.project?.tracks == whole.tracks && self.timeline.playhead == .zero } }
        _ = try await call("player.seek", ["time": .number(0)])
        _ = await settled()
        timeline.tool = .blade
        // What it has open it goes on reading.
        try fm.moveItem(at: file, to: away)
        await runtime.player.reopen()
        check("the film goes on without a lost file", runtime.player.duration == s(17) && runtime.player.lastError != nil, "\(runtime.player.duration.seconds)")
        // From the dark title, and from a picture to the empty place.
        for (name, track, t, last) in [("over the film", over, 9.0, 3.0), ("in the middle of it", main, 13.5, 5)] {
            let other = await film(rest, last), want = await film(rest, t)
            hover(last, main)
            _ = await until { Self.difference(self.playerView.stillImage, other) < 2 }
            hover(t, track)
            let shown = await until { Self.difference(self.playerView.stillImage, want) < 2 }
            check("the blade over a lost clip \(name) shows the film without it", shown && want != nil && Self.difference(want, other) > 4, "off by \(Self.difference(playerView.stillImage, want))")
        }
        hover(18.5, main)
        let clear = await until(1.5) { self.playerView.stillImage == nil }
        check("the blade over a lost clip at the end: the player's picture, and the line stays", clear && !previewShown && timeline.aim?.time == s(18.5) && runtime.player.currentTime == .zero, "covered \(playerView.stillImage != nil), line at \(timeline.aim?.time.seconds ?? -1)")
        try fm.moveItem(at: away, to: file)
        await runtime.player.reopen()
        let want = await film(whole, 18.5)
        check("  and its frame once the file is back", await until { want != nil && Self.difference(self.playerView.stillImage, want) < 2 }, "off by \(Self.difference(playerView.stillImage, want))")
        timeline.mouseExited(with: mouse(.mouseMoved, .zero))
        while await steps() > from, await currentProject()?.media.contains(where: { $0.id == own }) == true { _ = try await call("history.undo", [:]) }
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
        // Short enough to stay over one shot: a paste goes around music (GestureTests).
        // And not the sound of the shots, which a paste goes around too.
        let music = made(try await call("track.add", ["kind": .string("audio"), "name": .string("Music")]))
        let m = made(try await call("clip.add", ["asset": .string(asset.raw), "track": .string(music.raw), "start": .number(2.5), "sourceStart": .number(1), "sourceDuration": .number(1)]))
        // A second one on each, where the first paste does not reach.
        let o2 = made(try await call("clip.add", ["asset": .string(asset.raw), "track": .string(over.raw), "start": .number(8), "sourceStart": .number(5), "sourceDuration": .number(2)]))
        let m2 = made(try await call("clip.add", ["asset": .string(asset.raw), "track": .string(music.raw), "start": .number(8), "sourceStart": .number(1), "sourceDuration": .number(2)]))
        guard let start = await currentProject() else { return }
        _ = await until { self.timeline.project?.tracks == start.tracks }
        func seek(_ t: Double) async throws {
            // An undo before it takes the playhead along, and that must be over: the last seek wins.
            _ = await until(1) { await self.steps() == self.followed?.revision && self.timeline.pendingSeek == nil }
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
                if track == main, let session = openSession, let end = row.first?.end {
                    let overlap = await session.windowState(since: revision - 1)
                    try await seek(end.seconds)
                    followPastes(overlap.news, in: session)
                    check("A second window load of the same undo keeps a fresh seek",
                          overlap.news.last?.op == .undo && (timeline.pendingSeek ?? runtime.player.currentTime) == end, "\(timeline.playhead.seconds)")
                    try await seek(t)
                }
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

        // Other steps that bring its clips back or take them away are no undo of a paste.
        // The film pulls the playhead back to its end only once it is built again, which takes a slow Mac a while.
        func settled() async {
            _ = await until(15) {
                let now = await self.steps()
                return now == self.followed?.revision && now == self.runtime.player.revision && self.timeline.pendingSeek == nil && self.timeline.playhead == self.runtime.player.currentTime
            }
        }
        for (name, t) in [("an agent's deletion", 4.0), ("a change of version", 4), ("a deletion at the end", 12)] {
            let other = name.contains("version")
            if other { _ = try await call("version.add", ["name": .string("Other")]) }
            timeline.select([b])
            copy(nil)
            try await seek(t)
            paste(nil)
            _ = await until { new(self.timeline.project, main).count == 1 && self.timeline.playhead == new(self.timeline.project, main).last?.end }
            await settled()
            let to = timeline.playhead
            if other, let first = project?.versions.first(where: { $0.id != project?.version }) { _ = try await call("version.switch", ["id": .string(first.id.raw)]) } else {
                try await EditContext.$current.withValue(EditContext(author: Author(kind: .agent, name: "Test", id: "uitest"))) {
                    _ = try await call("clip.remove", ["ids": .array(new(await currentProject(), main).map { .string($0.id.raw) })])
                }
            }
            _ = await until { new(self.timeline.project, main).isEmpty }
            await settled()
            // At the end the film itself has taken it back there.
            if t < 12 { try await seek(t) }
            var heads = [timeline.playhead.seconds]
            for (tool, n) in [("history.undo", 1), ("history.redo", 0), ("history.undo", 1)] {
                _ = try await call(tool, [:])
                _ = await until { new(self.timeline.project, main).count == n }
                await settled()
                heads.append(timeline.playhead.seconds)
            }
            check("undo and redo of \(name) leave the playhead", heads == [t, t, t, t] && to > s(t), "\(heads)")
            _ = try await call("player.seek", ["time": .number(to.seconds)])
            _ = await until { self.timeline.playhead == to && self.runtime.player.currentTime == to }
            _ = handleKey("cmd+z")
            check("  and undoing the paste itself takes it back", await until { new(self.timeline.project, main).isEmpty && self.timeline.playhead == s(t) }, "\(timeline.playhead.seconds)")
            await settled()
            if other { _ = handleKey("cmd+z") }
            _ = await back(to: start)
        }

        // An agent moves the pasted clip by taking it out and pasting it, and it keeps its id.
        timeline.select([o])
        copy(nil)
        try await seek(5)
        paste(nil)
        _ = await until { new(self.timeline.project, over).count == 1 && self.timeline.playhead == s(8) }
        await settled()
        if let c = new(await currentProject(), over).first {
            let commands: [(String, JSONValue)] = [("clip.remove", .object(["ids": .array([.string(c.id.raw)])])), ("clip.paste", .object(["clips": try JSONValue(encoding: [CopiedClip(track: over, clip: c)]), "start": .number(10)]))]
            try await EditContext.$current.withValue(EditContext(author: Author(kind: .agent, name: "Test", id: "uitest"))) {
                _ = try await call("batch.apply", ["commands": .array(commands.map { .object(["name": .string($0.0), "args": $0.1]) })])
            }
            _ = await until { self.clip(self.timeline.project, c.id)?.start == s(10) }
            await settled()
            var heads = [timeline.playhead.seconds], starts = [clip(timeline.project, c.id)?.start.seconds ?? -1]
            for (tool, at) in [("history.undo", 5.0), ("history.redo", 10), ("history.undo", 5)] {
                _ = try await call(tool, [:])
                _ = await until { self.clip(self.timeline.project, c.id)?.start == s(at) }
                await settled()
                heads.append(timeline.playhead.seconds)
                starts.append(clip(timeline.project, c.id)?.start.seconds ?? -1)
            }
            check("undo and redo of a move that pastes the clip under its id leave the playhead", heads == [8, 8, 8, 8] && starts == [10, 5, 10, 5], "\(heads), clip at \(starts)")
            _ = try await call("player.seek", ["time": .number(8)])
            _ = await until { self.timeline.playhead == s(8) && self.runtime.player.currentTime == s(8) }
            heads = []
            for (tool, n) in [("history.undo", 0), ("history.redo", 1)] {
                _ = try await call(tool, [:])
                _ = await until { new(self.timeline.project, over).count == n }
                await settled()
                heads.append(timeline.playhead.seconds)
            }
            check("  and the paste itself takes it back and forward", heads == [5, 8], "\(heads)")
        } else { check("a pasted clip to move", false, "") }
        _ = await back(to: start)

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
    static func difference(_ a: CGImage?, _ b: CGImage?) -> Double {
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
