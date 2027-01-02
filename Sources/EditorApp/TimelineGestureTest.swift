import AppKit
import EditorCore
import EditorKit

/// The self-test's part on gestures that take several clips at once, or are
/// done to a film that changed since: what is held moves once, music stays,
/// a gap is looked at again, and a key does what its own arguments say.
extension MainWindowController {
    func testGestures(asset: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        let before = timelineSettings
        defer {
            try? runtime.editor.settings.update { $0.timeline = before }
            dragSettingsChanged()
        }
        try runtime.editor.settings.update { $0.timeline = .init() }
        guard let (main, over, a, b, c, o, start) = try await stage(asset) else { return check("a timeline for gestures", false, "") }
        comeForward()
        func s(_ x: Double) -> Time { Time(seconds: x) }
        func spans(_ p: Project?, _ track: EntityID) -> [[Double]] { (p?.tracks.first { $0.id == track }?.clips ?? []).map { [$0.start, $0.end].map { ($0.seconds * 1000).rounded() / 1000 } } }
        /// Undoes everything since the start.
        func back() async {
            for _ in 0..<12 {
                guard let p = await currentProject(), p.tracks != start.tracks || p.markers != start.markers else { break }
                _ = try? await call("history.undo", [:])
            }
            _ = await until { self.timeline.project?.tracks == start.tracks && self.timeline.project?.markers == start.markers }
        }
        func settled(_ done: @escaping (Project) -> Bool) async -> Bool {
            await until { guard let p = await self.currentProject(), done(p) else { return false }; return self.timeline.project?.tracks == p.tracks && self.timeline.plan == nil }
        }
        /// As an agent does it: nothing follows.
        func agent(_ name: String, _ args: [String: JSONValue]) async throws -> JSONValue {
            try await EditContext.$current.withValue(EditContext(author: Author(kind: .agent, id: "gestures"))) { try await self.call(name, args) }
        }
        let frame = start.settings.frameRate.frameDuration.seconds
        func ms(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }

        // A shot and its title, a frame on.
        _ = try await agent("clip.move", ["id": .string(o.raw), "start": .number(5)])
        _ = await settled { spans($0, over) == [[5, 8]] }
        timeline.select([b, o])
        press(47, ".", [])
        var ok = await settled { spans($0, over) == [[ms(5 + frame), ms(8 + frame)]] && spans($0, main)[1] == [ms(4 + frame), ms(8 + frame)] }
        check("a frame moves a shot and its title once", ok, "\(spans(await currentProject(), main)) | \(spans(await currentProject(), over))")
        _ = handleKey("cmd+z")
        check("  and one undo takes both back", await settled { spans($0, over) == [[5, 8]] && spans($0, main) == [[0, 4], [4, 8], [8, 12]] }, "")

        // Both put in with ⌥, into another shot with a title of its own.
        let r = try await agent("clip.add", ["asset": .string(asset.raw), "track": .string(over.raw), "start": .number(9), "sourceStart": .number(5), "sourceDuration": .number(1)])
        _ = await settled { spans($0, over).count == 2 }
        let t = EntityID(r["applied"]?.arrayValue?.first?["args"]?["id"]?.stringValue ?? "")
        timeline.select([b, o])
        if let d = HandDrag(self, clip: b) {
            d.move(to: s(10), .track(main), [.control, .option])
            let shown = timeline.plan?.project
            check("⌥ shows each title over its shot", clip(shown, o)?.start == s(7) && clip(shown, t)?.start == s(5), "\(spans(shown, main)) | \(spans(shown, over)), \(timeline.plan?.note ?? "")")
            d.letGo()
            ok = await settled { spans($0, main) == [[0, 4], [4, 6], [6, 10], [10, 12]] && spans($0, over) == [[5, 6], [7, 10]] }
            check("and that is what happens", ok, "\(spans(await currentProject(), main)) | \(spans(await currentProject(), over))")
        } else { check("a shot to put in", false, "") }
        await back()

        // Music is in the way like a locked clip.
        let sounds = EntityID((try await agent("track.add", ["kind": .string("audio")]))["applied"]?.arrayValue?.first?["args"]?["id"]?.stringValue ?? "")
        func sound(_ at: Double, _ length: Double) async throws -> EntityID {
            let r = try await agent("clip.add", ["asset": .string(asset.raw), "track": .string(sounds.raw), "start": .number(at), "sourceStart": .number(1), "sourceDuration": .number(length)])
            return EntityID(r["applied"]?.arrayValue?.first?["args"]?["id"]?.stringValue ?? "")
        }
        let cue = try await sound(1, 0.5), music = try await sound(3, 10)
        _ = await settled { spans($0, sounds).count == 2 }
        timeline.select([a, cue])
        if let d = HandDrag(self, clip: a) {
            d.move(to: s(7), .track(main), .control)
            let label = timeline.plan?.label ?? "", plan = timeline.plan
            check("a drop that would move the music says so before it lands", label.contains("stays where it is") && plan?.limited == true && plan?.commands.isEmpty == true, label)
            d.letGo()
            check("  and changes nothing", await settled { spans($0, sounds) == [[1, 1.5], [3, 13]] && spans($0, main)[0] == [0, 4] }, "")
        } else { check("a shot with its cue", false, "") }
        timeline.select([cue])
        if let d = HandDrag(self, clip: cue) {
            d.move(to: s(4), .track(sounds), .control)
            check("a cue goes beside the music, however far", clip(timeline.shown, cue)?.start == s(2.5) && clip(timeline.shown, music)?.start == s(3), "\(spans(timeline.shown, sounds))")
            d.cancel()
        } else { check("a cue to drag", false, "") }
        await back()

        // A gap that an agent filled between the click and the key.
        _ = try await agent("clip.remove", ["ids": .array([.string(b.raw)]), "ripple": .bool(false)])
        _ = await settled { spans($0, main) == [[0, 4], [8, 12]] }
        let gap = TimelineView.Gap(track: main, range: TimeRange(start: s(4), end: s(8)))
        _ = try await agent("clip.add", ["asset": .string(asset.raw), "track": .string(main.raw), "start": .number(5), "sourceStart": .number(5), "sourceDuration": .number(1)])
        let revision = await runtime.editor.session?.revision
        await timeline.close(gap)?.value
        let same = await runtime.editor.session?.revision == revision, kept = spans(await currentProject(), main)
        check("a gap that was filled meanwhile is not closed", same && kept == [[0, 4], [5, 6], [8, 12]], "\(kept)")
        await back()

        // A key with more to say than the old ones had is the command itself.
        timeline.select([])
        _ = try? await call("player.seek", ["time": .number(6)])
        _ = await until { self.timeline.pendingSeek == nil && self.timeline.playhead == s(6) }
        func key(_ more: [String: JSONValue]) { runBinding(tool: "timeline.deleteToEdge", args: .object(["time": .string("$playhead"), "side": .string("right")].merging(more) { $1 })) }
        key(["ripple": .bool(false)])
        check("a key with ripple off leaves the gap", await settled { spans($0, main) == [[0, 4], [4, 6], [8, 12]] }, "\(spans(await currentProject(), main))")
        await back()
        let now = await runtime.editor.session?.revision
        key(["dryRun": .bool(true)])
        key(["ifRevision": .number(0)])
        _ = await until(0.6) { false }
        let still = await runtime.editor.session?.revision == now
        check("one that only tries, or is out of date, changes nothing", still, "")

        // Two markers on one frame.
        func marker(_ name: String) async throws -> EntityID {
            EntityID((try await agent("marker.add", ["time": .number(6), "name": .string(name)]))["applied"]?.arrayValue?.first?["args"]?["id"]?.stringValue ?? "")
        }
        let made = [try await marker("Hook"), try await marker("Drop")]
        _ = await until { self.timeline.project.map { p in made.allSatisfy { id in p.markers.contains { $0.id == id } } } == true }
        let both = (timeline.project?.markers ?? []).filter { made.contains($0.id) }, order = both.map(\.id), names = both.map(\.name)
        guard both.count == 2 else { return check("two markers", false, "\(made.map(\.raw)) in \(timeline.project?.markers.map(\.id.raw) ?? [])") }
        check("one flag names both", timeline.flagName(at: s(6)) == names.joined(separator: ", "), timeline.flagName(at: s(6)) ?? "none")
        let flag = NSPoint(x: timeline.xPosition(s(6)) + 3, y: timeline.laneY)
        let menu = timeline.menu(for: mouse(.rightMouseDown, flag))?.items ?? []
        check("its menu has each by name", names.allSatisfy { n in menu.contains { $0.title == n } } && ["Go to Marker", "Rename…", "Remove Marker"].allSatisfy { w in menu.filter { $0.title == w }.compactMap { $0.representedObject as? String } == order.map(\.raw) },
              menu.map(\.title).joined(separator: ", "))
        let d = HandDrag(self, at: flag)
        d.go(by: 40, 0, .control)
        d.letGo()
        ok = await until { let p = await self.currentProject(); return p?.markers.first { $0.id == order[0] }?.time == s(7) && p?.markers.first { $0.id == order[1] }?.time == s(6) }
        check("a drag takes the one named first", ok, "\(timeline.project?.markers.map { "\($0.name) \($0.time.seconds)" } ?? [])")
        await back()
        _ = c
    }
}
