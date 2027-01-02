import AppKit
import EditorCore
import EditorKit

/// The self-test's part on edits that end somewhere else than they began, and
/// on the sound of a shot: a key pressed just before another film opens, a
/// batch and arguments on a key of the person's own, and what is said when
/// something cannot keep step.
extension MainWindowController {
    /// Holds the window still while `work` is done, as when another program is
    /// quicker than what the window was about to do.
    private func meanwhile(_ work: @escaping @Sendable () async -> Void) {
        let done = DispatchSemaphore(value: 0)
        Task.detached { await work(); done.signal() }
        _ = done.wait(timeout: .now() + 10)
    }

    func testSteps(asset: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        let before = timelineSettings
        defer {
            try? runtime.editor.settings.update { $0.timeline = before }
            dragSettingsChanged()
        }
        try runtime.editor.settings.update { $0.timeline = .init() }
        guard let (main, over, a, b, c, o, first) = try await stage(asset), let session = openSession else { return check("a timeline for steps", false, "") }
        comeForward()
        func s(_ x: Double) -> Time { Time(seconds: x) }
        func spans(_ p: Project?, _ track: EntityID) -> [[Double]] { (p?.tracks.first { $0.id == track }?.clips ?? []).map { [$0.start, $0.end].map { ($0.seconds * 1000).rounded() / 1000 } } }
        func all(_ p: Project?) -> [[[Double]]] { (p?.tracks ?? []).map { spans(p, $0.id) } }
        func settled(_ done: @escaping (Project) -> Bool) async -> Bool {
            await until { guard let p = await self.currentProject(), done(p) else { return false }; return self.project?.version == p.version && self.timeline.project?.tracks == p.tracks && self.timeline.project?.markers == p.markers && self.timeline.plan == nil }
        }
        let bot = EditContext(author: Author(kind: .agent, id: "steps"))
        /// As an agent does it: nothing follows.
        @discardableResult func agent(_ name: String, _ args: [String: JSONValue]) async throws -> JSONValue { try await EditContext.$current.withValue(bot) { try await self.call(name, args) } }
        func made(_ r: JSONValue) -> EntityID { EntityID(r["applied"]?.arrayValue?.first?["args"]?["id"]?.stringValue ?? "") }
        func back(to p: Project) async {
            for _ in 0..<12 {
                guard let now = await currentProject(), now.tracks != p.tracks || now.markers != p.markers || now.version != p.version else { break }
                _ = try? await agent("history.undo", [:])
            }
            _ = await settled { $0.tracks == p.tracks && $0.markers == p.markers }
            timeline.select([])
        }
        func seek(_ t: Double) async {
            timeline.go(to: s(t))
            _ = await until { self.timeline.pendingSeek == nil && self.timeline.playhead == s(t) }
        }
        func saying(_ words: String) async -> Bool { await until { self.message?.0.contains(words) == true } }

        // 1. Every edit by key or mouse, with another version open by the time it is done.
        // That version has the same clips under the same names.
        try await agent("marker.add", ["time": .number(6), "name": .string("Hook")])
        try await agent("clip.remove", ["ids": .array([.string(b.raw)]), "ripple": .bool(false)])
        let card = made(try await agent("plan.add", ["what": .string("Step")]))
        try await agent("plan.attach", ["card": .string(card.raw), "media": .string(asset.raw), "from": .number(0), "to": .number(1)])
        _ = await settled { spans($0, main) == [[0, 4], [8, 12]] && $0.markers.count == first.markers.count + 1 }
        guard let gapped = await currentProject(), let hook = gapped.markers.first(where: { $0.name == "Hook" }) else { return check("a film with a gap", false, "") }
        func pickGap() -> NSPoint {
            let p = timeline.point(at: s(6), track: main) ?? .zero
            HandDrag(self, at: p).letGo()
            return p
        }
        typealias Act = () -> Void
        let edits: [(String, () async -> Act?)] = [
            ("Delete on a gap", { _ = pickGap(); return self.timeline.pickedGap == nil ? nil : { _ = self.handleKey("delete") } }),
            ("Close This Gap", { [timeline] in let p = pickGap(); return timeline.menu(for: self.mouse(.rightMouseDown, p))?.items.first { $0.title.hasPrefix("Close This Gap") }.map { i in { _ = i.target?.perform(i.action, with: i) } } }),
            ("Delete", { self.timeline.select([a]); return { _ = self.handleKey("delete") } }),
            ("⌘D", { self.timeline.select([a]); return { _ = self.handleKey("cmd+d") } }),
            ("⌘V", { self.timeline.select([o]); _ = self.handleKey("cmd+c"); return { self.paste(nil) } }),
            ("⌘B", { await seek(3); return { _ = self.handleKey("cmd+b") } }),
            ("Q", { await seek(3); return { _ = self.handleKey("q") } }),
            (".", { self.timeline.select([o]); return { _ = self.handleKey(".") } }),
            ("a marked range", { self.timeline.markedRange = (s(1), s(2)); return { self.cutMarked() } }),
            ("a marker's menu", { [timeline] in timeline.menu(for: self.mouse(.rightMouseDown, NSPoint(x: timeline.xPosition(hook.time) + 3, y: timeline.laneY)))?.items.first { $0.title == "Remove Marker" }.map { i in { _ = i.target?.perform(i.action, with: i) } } }),
            ("a shot's take from the strip", { [planStrip] in
                _ = await self.until { planStrip.plan.rows.contains { $0.card.id == card && !$0.card.takes.isEmpty } }
                guard let r = planStrip.plan.rows.first(where: { $0.card.id == card }) else { return nil }
                let box = planStrip.rect(of: r), menu = planStrip.menu(for: self.mouse(.rightMouseDown, NSPoint(x: box.midX, y: box.midY), in: planStrip))
                return menu?.item(withTitle: "Add Its Take at Playhead").map { i in { _ = i.target?.perform(i.action, with: i) } }
            }),
            ("letting a clip go", { guard let d = HandDrag(self, clip: o) else { return nil }; d.move(to: s(6), .track(over), .control); return { d.letGo() } }),
        ]
        for (name, ready) in edits {
            guard let act = await ready() else { check("\(name), and another version opens", false, "not ready"); continue }
            show("-")
            let was = await session.revision
            act()
            meanwhile { _ = try? await EditContext.$current.withValue(bot) { try await session.apply([AddVersion(name: "Short")]) } }
            let said = await saying("Another version is open now, so nothing was changed"), now = await currentProject(), more = await session.revision - was
            check("\(name), and another version opens: it is left alone", said && more == 1 && now?.tracks == gapped.tracks && now?.markers == gapped.markers, "\(more) steps, \(message?.0 ?? ""), \(all(now))")
            timeline.markedRange = nil
            await back(to: gapped)
        }
        // Without one each of them does what it says: the gap closes.
        _ = pickGap()
        _ = handleKey("delete")
        check("and with none the gap closes", await settled { spans($0, main) == [[0, 4], [4, 8]] }, "\(spans(await currentProject(), main))")
        await back(to: first)

        // 2. A batch on a key is the agent's batch. As one gesture the title over b would go along.
        try await agent("clip.move", ["id": .string(o.raw), "start": .number(5)])
        _ = await settled { spans($0, over) == [[5, 8]] }
        guard let ahead = await currentProject() else { return }
        let batch: JSONValue = .object(["commands": .array([
            .object(["name": .string("timeline.split"), "args": .object(["time": .number(6), "tracks": .array([.string(over.raw)])])]),
            .object(["name": .string("clip.remove"), "args": .object(["ids": .array([.string(a.raw)])])]),
        ])])
        try await agent("batch.apply", batch.objectValue ?? [:])
        let wanted = all(await currentProject())
        await back(to: ahead)
        runBinding(tool: "batch.apply", args: batch)
        check("a batch on a key does what it does from an agent", await settled { all($0) == wanted }, "\(all(await currentProject())), not \(wanted)")
        _ = handleKey("cmd+z")
        check("  and one undo takes it back", await settled { $0.tracks == ahead.tracks }, "")
        await back(to: first)

        // 3. What a key says goes along.
        timeline.select([o])
        _ = handleKey("cmd+c")
        await seek(7)
        runBinding(tool: "ui.paste", args: .object(["time": .number(3), "mode": .string("overwrite")]))
        check("a paste key with a time and a mode", await settled { spans($0, over) == [[2, 3], [3, 6]] } && timeline.playhead == s(7), "\(spans(await currentProject(), over)), playhead \(timeline.playhead.seconds)")
        await back(to: first)
        timeline.select([o])
        runBinding(tool: "ui.duplicate", args: .object(["ids": .array([.string(c.raw)])]))
        check("a duplicate key with clips of its own", await settled { spans($0, main) == [[0, 4], [4, 8], [8, 12], [12, 16]] && spans($0, over) == [[2, 5]] }, "\(all(await currentProject()))")
        await back(to: first)
        await seek(7)
        for args in [nil, JSONValue.object([:])] {
            runBinding(tool: "ui.paste", args: args)
            check("a paste key that says nothing more goes to the playhead", await settled { spans($0, over) == [[2, 5], [7, 10]] }, "\(spans(await currentProject(), over))")
            await back(to: first)
            await seek(7)
        }

        // 4. ⌥ with a shot and its title: the same film by either.
        try await agent("clip.move", ["id": .string(o.raw), "start": .number(5)])
        _ = await settled { spans($0, over) == [[5, 8]] }
        guard let titled = await currentProject() else { return }
        var films: [[[Double]]] = []
        for (held, track, at) in [(b, main, 8.5), (o, over, 9.5)] {
            timeline.select([b, o])
            guard let d = HandDrag(self, clip: held) else { check("a clip to hold", false, ""); continue }
            d.move(to: s(at), .track(track), [.control, .option])
            let shown = all(timeline.plan?.project), note = timeline.plan?.note ?? ""
            d.letGo()
            _ = await settled { $0.tracks != titled.tracks }
            let p = await currentProject()
            check("⌥ by the \(held == b ? "shot" : "title") lands as shown", all(p) == shown && note.contains("cam") == false, "\(all(p)), not \(shown)")
            films.append(spans(p, main) + spans(p, over))
            await back(to: titled)
        }
        check("and leaves the same film, without black", films.count == 2 && films[0] == films[1] && films[0] == [[0, 4], [4, 4.5], [4.5, 8.5], [8.5, 12], [5.5, 8.5]], "\(films)")
        await back(to: first)

        // 5. ⌥ with a sound alone, beside music.
        let sounds = made(try await agent("track.add", ["kind": .string("audio")]))
        func sound(_ at: Double, _ length: Double, from: Double = 1) async throws -> EntityID {
            made(try await agent("clip.add", ["asset": .string(asset.raw), "track": .string(sounds.raw), "start": .number(at), "sourceStart": .number(from), "sourceDuration": .number(length)]))
        }
        let cue = try await sound(1, 0.5), music = try await sound(3, 10)
        _ = await settled { spans($0, sounds).count == 2 }
        guard let scored = await currentProject() else { return }
        if let d = HandDrag(self, clip: cue) {
            d.move(to: s(7), .track(sounds), [.control, .option])
            let label = timeline.plan?.label ?? "", takes = d.takes
            d.letGo()
            _ = await until(0.4) { false }
            let now = spans(await currentProject(), sounds)
            check("⌥ on the music says why not, and nothing moves", label.contains("stays where it is, and is in the way") && !takes && now == [[1, 1.5], [3, 13]], "\(label) \(now)")
        } else { check("a cue to put in", false, "") }
        if let d = HandDrag(self, clip: cue) {
            d.move(to: s(2), .track(sounds), [.control, .option])
            d.letGo()
            check("⌥ in front of it goes in, and the music stays", await settled { spans($0, sounds) == [[2, 2.5], [3, 13]] }, "\(spans(await currentProject(), sounds))")
        }
        await back(to: scored)

        // 7. A paste that goes elsewhere says so.
        timeline.select([cue])
        _ = handleKey("cmd+c")
        await seek(7)
        show("-")
        paste(nil)
        let told = await saying("is in the way"), kept = clip(await currentProject(), music)?.start
        check("a paste beside the music says where it went, and why", told && message?.0.hasPrefix("Pasted at ") == true && kept == s(3), message?.0 ?? "")
        await back(to: first)

        // 6. The sound of b from half a second before it, and music after it.
        let lane = made(try await agent("track.add", ["kind": .string("audio")]))
        func voice(_ at: Double, _ from: Double, _ length: Double) async throws { try await agent("clip.add", ["asset": .string(asset.raw), "track": .string(lane.raw), "start": .number(at), "sourceStart": .number(from), "sourceDuration": .number(length)]) }
        try await voice(3.5, 4.5, 4)
        try await voice(9, 1, 8)
        _ = await settled { spans($0, lane) == [[3.5, 7.5], [9, 17]] }
        guard let spoken = await currentProject() else { return }
        if let d = HandDrag(self, clip: b) {
            d.move(to: s(12), .track(main), .control)
            let label = timeline.plan?.label ?? "", takes = d.takes
            d.letGo()
            _ = await until(0.4) { false }
            check("a shot whose sound would be out of step says so before it lands", label.contains("keeps step with its shot") && !takes, label)
            check("  and stays", all(await currentProject()) == all(spoken), "\(all(await currentProject()))")
        } else { check("a shot with its sound", false, "") }
        show("-")
        timeline.select([a])
        press(51, "\u{7f}", [])
        check("a shot before it can go, and the sound that can't follow stays", await settled { spans($0, main) == [[0, 4], [4, 8]] && spans($0, lane) == [[3.5, 7.5], [9, 17]] }, "\(all(await currentProject()))")
        check("  which is said", await saying("stayed where it was, out of step with its shot: it would start before 0 s"), message?.0 ?? "")
        _ = handleKey("cmd+z")
        check("  and one undo takes both back", await settled { $0.tracks == spoken.tracks }, "")
        await back(to: first)

        try await testOtherFilm(main, check)
        try await testReasons(asset: asset, check)
    }

    /// The same with another project: a copy, with the same names in it. And two
    /// markers from before its frame rate changed.
    private func testOtherFilm(_ main: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        func s(_ x: Double) -> Time { Time(seconds: x) }
        guard let url = openSession?.url, let start = project, let clip = start.tracks.first(where: { $0.id == main })?.clips.dropFirst().first else { return }
        _ = try await call("clip.remove", ["ids": .array([.string(clip.id.raw)]), "ripple": .bool(false), "follow": .bool(false)])
        _ = await until { self.timeline.project?.tracks.first { $0.id == main }?.clips.count == 2 }
        HandDrag(self, at: timeline.point(at: s(6), track: main) ?? .zero).letGo()
        guard let gap = timeline.pickedGap else { return check("a gap to pick", false, "") }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-steps-\(UUID().uuidString).bombilla")
        defer { try? FileManager.default.trashItem(at: copy, resultingItemURL: nil) }
        _ = try await call("project.close", [:])
        try FileManager.default.copyItem(at: url, to: copy)
        _ = try await call("project.open", ["path": .string(copy.path)])
        _ = await until(10) { self.openSession?.url.lastPathComponent == copy.lastPathComponent && self.shownSession === self.openSession && self.project != nil }
        let there = await currentProject()
        check("a gap picked in one project is not picked in its copy", timeline.pickedGap == nil && there?.tracks.first { $0.id == main }?.gap(at: s(6)) == gap.range, "")
        show("-")
        await timeline.close(gap)?.value
        check("and closing it there changes nothing, and says so", await currentProject() == there && message?.0.contains("Another project is open now, so nothing was changed") == true, message?.0 ?? "")

        // Two frames at 60 are one at 24. The rate changes while the timeline is empty.
        let all = there?.tracks.flatMap { $0.clips.map { JSONValue.string($0.id.raw) } } ?? []
        _ = try await call("clip.remove", ["ids": .array(all), "follow": .bool(false)])
        for m in there?.markers ?? [] { _ = try await call("marker.remove", ["ids": .array([.string(m.id.raw)])]) }
        _ = try await call("project.setSettings", ["frameRate": .number(60)])
        _ = try await call("marker.add", ["time": .number(6), "name": .string("Hook")])
        _ = try await call("marker.add", ["time": .number(6 + 1.0 / 60), "name": .string("Drop")])
        _ = await until { self.timeline.project?.markers.count == 2 }
        check("two frames, two flags", timeline.flagName(at: s(6)) != "Hook, Drop", timeline.flagName(at: s(6)) ?? "")
        _ = try await call("project.setSettings", ["frameRate": .number(24)])
        _ = await until { self.timeline.project?.settings.frameRate.fps == 24 }
        timeline.pixelsPerSecond = 40
        timeline.scrollView?.contentView.scroll(to: .zero)
        let stored = timeline.project?.markers.map(\.time) ?? []
        check("one frame after the rate changed, one flag with both names", timeline.flagName(at: s(6)) == "Hook, Drop" && stored.count == 2 && stored[0] != stored[1], "\(timeline.flagName(at: s(6)) ?? "none") \(stored.map(\.seconds))")
        let flag = NSPoint(x: timeline.xPosition(s(6)) + 3, y: timeline.laneY), names = timeline.menu(for: mouse(.rightMouseDown, flag))?.items.map(\.title) ?? []
        check("its menu has both", names.contains("Hook") && names.contains("Drop"), names.joined(separator: ", "))
        let d = HandDrag(self, at: flag)
        d.go(by: 40, 0, .control)
        d.letGo()
        let went = await until { self.timeline.project?.markers.first { $0.name == "Hook" }?.time == s(7) }
        check("a drag takes the first, and the other keeps its time", went && timeline.project?.markers.first { $0.name == "Drop" }?.time == stored.last, "\(timeline.project?.markers.map { "\($0.name) \($0.time.seconds)" } ?? [])")

        _ = try await call("project.close", [:])
        _ = try await call("project.open", ["path": .string(url.path)])
        _ = await until(10) { self.shownSession === self.openSession && self.project?.tracks.first { $0.id == main }?.clips.count == 2 }
    }
}
