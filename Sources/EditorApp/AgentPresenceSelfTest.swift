import AppKit
import EditorCore
import EditorKit

/// The self-test's part on seeing an agent work (`AgentPresence`).
extension MainWindowController {
    func testAgentPresence(_ check: (String, Bool, String) -> Void) async throws {
        guard let session = await runtime.editor.session, let start = await currentProject(),
              let main = start.tracks.first(where: { $0.kind == .main }), main.clips.count >= 3 else {
            return check("clips for the agent's playhead", false, "")
        }
        let p = presence, r0 = await session.revision, (a, b, c) = (main.clips[0], main.clips[1], main.clips[2])
        let agent = EditContext(author: Author(kind: .agent, name: "self-test", id: "presence-test"))
        func asAgent(_ name: String, _ args: [String: JSONValue]) async throws {
            try await EditContext.$current.withValue(agent) { _ = try await call(name, args) }
        }
        func near(_ t: Double?, _ want: Time) -> Bool { t.map { abs($0 - want.seconds) < 0.02 } ?? false }
        func now() -> CFTimeInterval { CACurrentMediaTime() }
        /// Where a clip starts now: the agent's trims move what follows.
        func startNow(_ id: EntityID) async -> Time {
            await currentProject()?.tracks.lazy.flatMap(\.clips).first { $0.id == id }?.start ?? .zero
        }
        p.quiet = 4
        p.reduceMotionForTest = false
        defer {
            p.quiet = 10
            p.reduceMotionForTest = nil
        }
        go(to: .edit)
        _ = try await call("player.seek", ["time": .number(1)])
        _ = await until { self.timeline.playhead == Time(seconds: 1) && self.timeline.pendingSeek == nil }
        timeline.select([])
        timeline.zoomToFit()
        let unnamed = CommandRegistry.all.filter { command in
            let words = HistoryList.words([command.name]) { _ in nil }
            return command.spec.short.isEmpty || words.short == "Edit" || words.short.isEmpty || words.full.isEmpty || !command.spec.summary.hasPrefix(words.full)
        }.map { $0.name }
        check("every command has a short name and a description without a tool", unnamed.isEmpty, unnamed.joined(separator: ", "))

        let person = (timeline.playhead, timeline.selection, timeline.scrollView?.contentView.bounds.origin)
        let told = p.announced, moves = timeline.playheadChanges

        try await asAgent("edit.begin", ["title": .string("Tighten the cut")])
        try await asAgent("clip.trim", ["id": .string(b.id.raw), "edge": .string("end"), "by": .number(-0.5), "mode": .string("ripple")])
        var ok = await until { p.isLive && near(p.target, b.end - Time(seconds: 0.5)) }
        check("an agent's change moves its playhead to where it landed", ok, "\(p.target ?? -1) for \(b.end.seconds - 0.5)")
        check("and not the person's playhead, selection or scroll, and nothing plays",
              timeline.playheadChanges == moves && timeline.playhead == person.0 && timeline.selection == person.1 && timeline.scrollView?.contentView.bounds.origin == person.2 && !runtime.player.isPlaying, "")
        check("the clip it changed is ringed", p.rings[b.id] != nil, "\(p.rings.keys.sorted())")
        check("the pill names the change as History does", agentPill.said.contains("Trim") && agentPill.full.contains("Trim or extend a clip"), agentPill.said)

        try await asAgent("clip.setAudio", ["ids": .array([.string(a.id.raw)]), "gainDB": .number(-3)])
        ok = await until { near(p.target, a.start) }
        check("the next change glides there in 120 to 180 ms", ok && (0.12...0.18).contains(p.lastGlide), "\(p.lastGlide)")
        check("VoiceOver is told once per run, not per change", p.announced == told + 1, "\(p.announced - told)")
        ok = await until(2) { p.ringAlpha(b.id, now()) == 0 && p.ringAlpha(a.id, now()) == 0 && p.view.picture.rings.isEmpty }
        check("the rings let go after about a second", ok, "")

        check("the hollow head stays sky on both sides of zero without a ring", p.view.skyAtZero(), "\(p.view.picture)")

        // Out of view: a mark at the edge, and a click on the pill goes there.
        if let sv = timeline.scrollView {
            timeline.pixelsPerSecond = 1500
            sv.contentView.scroll(to: NSPoint(x: max(0, timeline.bounds.width - sv.contentSize.width), y: 0))
            sv.reflectScrolledClipView(sv.contentView)
        }
        ok = await until { p.view.edge == .left }
        check("out of view, a mark at the edge says which way", ok, "\(String(describing: p.view.edge))")
        agentPill.clickWords()
        ok = await until {
            guard let t = p.target else { return false }
            let x = self.timeline.x(Time(seconds: t)), v = self.timeline.visibleRect
            return x >= v.minX + TimelineView.headerWidth && x <= v.maxX && p.view.edge == nil
        }
        check("a click on the pill scrolls to the agent's playhead", ok, "")
        check("and the person's playhead stays", timeline.playhead == person.0, "")
        timeline.zoomToFit()

        // A drag of the person's: the agent's marks wait under it, and show once it is let go.
        if let hold = HandDrag(self, clip: b.id) {
            hold.move(to: b.start + Time(seconds: 0.4), .track(main.id))
            _ = await until { p.dragging }
            let before = p.target, r = await session.revision
            try await asAgent("clip.setAudio", ["ids": .array([.string(c.id.raw)]), "gainDB": .number(-6)])
            ok = await until { self.revision > r && p.run != nil }
            let waits = ok && p.dragging && p.target == before && p.rings[c.id] == nil && p.view.picture.rings.isEmpty && p.headAlpha(now()) == 0
            check("while the person drags, the agent's marks wait under the drag", waits, "target \(p.target ?? -1), rings \(p.rings.keys.sorted())")
            hold.cancel()
            let cStart = await startNow(c.id)
            ok = await until { !p.dragging && p.rings[c.id] != nil && near(p.target, cStart) }
            check("let go, they show", ok, "\(p.target ?? -1)")
        } else {
            check("a clip to hold", false, "")
        }

        // Reduce Motion: it jumps, and the ring appears and goes without fading.
        p.reduceMotionForTest = true
        try await asAgent("clip.setAudio", ["ids": .array([.string(b.id.raw)]), "gainDB": .number(-2)])
        ok = await until { near(p.target, b.start) && p.rings[b.id] != nil }
        let t0 = now()
        check("with Reduce Motion the playhead jumps and the ring just appears", ok && p.lastGlide == 0 && p.ringAlpha(b.id, t0) == 1 && p.headAlpha(t0) == 1,
              "glide \(p.lastGlide), ring \(p.ringAlpha(b.id, t0))")
        try? await Task.sleep(nanoseconds: 700_000_000)
        let lit = p.ringAlpha(b.id, now())
        ok = await until(1.5) { p.ringAlpha(b.id, now()) == 0 }
        check("and goes without fading", lit == 1 && ok, "\(lit)")
        p.reduceMotionForTest = false

        // The run is over: quiet for a while, or the person changes something.
        go(to: .plan)
        ok = await until(p.quiet + 2) { p.run == nil && p.headTime(now()) == nil }
        check("when the agent goes quiet its playhead goes away", ok && agentPill.doing == nil, agentPill.said)
        try await asAgent("clip.setAudio", ["ids": .array([.string(a.id.raw)]), "gainDB": .number(-1)])
        ok = await until { p.isLive }
        check("the same run resumes silently away from Edit", ok && here == .plan && p.announced == told + 1, "\(p.announced - told)")
        agentPill.clickWords()
        check("only a deliberate click goes back to Edit", here == .edit, here.rawValue)
        _ = try await call("clip.setAudio", ["ids": .array([.string(a.id.raw)]), "gainDB": .number(0)])
        ok = await until(1) { p.run == nil }
        check("a change by the person ends the agent's run at once", ok, "")
        _ = await until(1) { p.headTime(now()) == nil }
        try await EditContext.$current.withValue(agent) { _ = try await call("timeline.get", [:]) }
        try? await Task.sleep(nanoseconds: 300_000_000)
        check("an agent that only reads shows nothing", !p.isLive && p.headTime(now()) == nil, "")

        // First change from a stopped clock. Carry longer than the ring's entire life.
        if let hold = HandDrag(self, clip: b.id) {
            hold.move(to: b.start + Time(seconds: 0.4), .track(main.id))
            let before = revision
            try await asAgent("edit.begin", ["title": .string("Levels")])
            try await asAgent("clip.setAudio", ["ids": .array([.string(c.id.raw)]), "gainDB": .number(-7)])
            ok = await until { self.revision > before && p.run != nil }
            let waited = ok && p.dragging && p.target == nil && p.rings.isEmpty && p.view.picture == .none
            try await Task.sleep(nanoseconds: 1_350_000_000)
            check("the first edit waits through a long drag", waited && p.dragging && p.target == nil && p.rings.isEmpty, "\(p.target ?? -1)")
            check("a different group speaks once", p.announced == told + 2, "\(p.announced - told)")
            hold.cancel()
            let target = await startNow(c.id)
            ok = await until { near(p.target, target) && p.ringAlpha(c.id, now()) > 0 && !p.view.picture.rings.isEmpty }
            check("cancel gives the first edit a fresh ring", ok, "\(p.target ?? -1)")
        } else { check("a clip for a first edit during a hold", false, "") }

        let mixed = try await session.mixedEdits(a.id, b.id, c.id, agent)
        ok = await until { self.revision == mixed }
        let at = await startNow(c.id)
        check("of two agents and a person only the last agent's own edit lights", ok && near(p.target, at) && Set(p.rings.keys) == [c.id] &&
              timeline.highlight == [c.id] && agentRun?.agent == "self-test" && agentPill.full.contains("Third shot") && agentPill.said.contains("1 clip · Audio"), agentPill.full)
        try await asAgent("edit.begin", ["title": .string("Update headline")])
        try await asAgent("clip.setAudio", ["ids": .array([.string(b.id.raw)]), "gainDB": .number(-9)])
        _ = await until { self.revision == mixed + 1 }
        try await asAgent("history.undo", [:])
        ok = await until { self.revision == mixed + 2 }
        check("undo names what was undone without lighting the run underneath", ok && p.target == nil && p.rings.isEmpty &&
              agentPill.full.contains("Undo: Update headline") && !agentPill.full.contains("Third shot") && agentPill.undo.isHidden, agentPill.full)
        try await asAgent("edit.begin", ["title": .string("New cut")])
        try await asAgent("clip.setAudio", ["ids": .array([.string(a.id.raw)]), "gainDB": .number(-4)])
        _ = await until { p.isLive }
        try await asAgent("version.add", [:])
        ok = await until { self.project?.version != start.version }
        check("a new version leaves no earlier destination or ring", ok && p.target == nil && p.rings.isEmpty && timeline.highlight.isEmpty, agentPill.said)
        try await asAgent("clip.setAudio", ["ids": .array([.string(a.id.raw)]), "gainDB": .number(-5)])
        _ = await until { p.isLive }
        try await asAgent("edit.begin", ["title": .string("Make room")])
        try await asAgent("track.add", ["kind": .string("overlay")])
        ok = await until { self.agentRun?.title == "Make room" }
        check("a track alone has only the pill", ok && !agentPill.isHidden && p.target == nil && p.rings.isEmpty, agentPill.said)
        try await asAgent("clip.setAudio", ["ids": .array([.string(b.id.raw)]), "gainDB": .number(-8)])
        ok = await until { p.isLive && !p.rings.isEmpty }
        agentPill.close.performClick(nil)
        check("close clears both kinds of marks immediately", ok && p.target == nil && p.rings.isEmpty && timeline.highlight.isEmpty && p.view.isHidden, "")

        try await testAgentEdge(check, agent)
        if let hold = HandDrag(self, clip: b.id) {
            hold.move(to: .zero, .above, .control)
            let r = revision
            try await asAgent("edit.begin", ["title": .string("Sound")])
            try await asAgent("clip.setAudio", ["ids": .array([.string(c.id.raw)]), "gainDB": .number(-10)])
            let waiting = await until { self.revision > r && p.dragging && p.target == nil && hold.takes }
            hold.letGo()
            ok = await until { self.revision > r + 1 && !p.dragging }
            check("a committed drop wins over a waiting edit", waiting && ok && p.run == nil && p.target == nil && p.rings.isEmpty, "")
        } else { check("a clip for a committed drop", false, "") }

        _ = try await call("history.revertTo", ["revision": .number(Double(r0))])
        _ = await until { self.timeline.project?.tracks == start.tracks }
        timeline.zoomToFit()
        timeline.select([])
        if let hold = HandDrag(self, clip: b.id) {
            let before = revision
            hold.move(to: b.start + Time(seconds: 0.4), .track(main.id))
            try await asAgent("edit.begin", ["title": .string("Shorten the cut")])
            try await asAgent("clip.setAudio", ["ids": .array([.string(c.id.raw)]), "gainDB": .number(-6)])
            let waiting = await until { self.revision == before + 1 && p.dragging && p.run != nil && p.target == nil }
            try await asAgent("clip.remove", ["ids": .array([.string(b.id.raw)]), "ripple": .bool(true)])
            let dropped = await until { self.revision == before + 2 && !p.dragging }
            check("removing the dragged clip lands at its cut after the held edit", waiting && dropped && near(p.target, b.start),
                  "\(p.target ?? -1) for \(b.start.seconds)")
            hold.letGo()
            _ = try await call("history.undo", ["whole": .bool(true)])
            _ = await until { self.timeline.project?.tracks == start.tracks && p.run == nil }
            timeline.select([])
        } else { check("a clip to remove during a drag", false, "") }

        try await asAgent("edit.begin", ["title": .string("Before reopening")])
        try await asAgent("clip.setAudio", ["ids": .array([.string(c.id.raw)]), "gainDB": .number(-11)])
        ok = await until { p.isLive }
        _ = try await call("project.close", [:])
        _ = try await call("project.open", ["path": .string(session.url.path)])
        let reopened = await until { self.openSession != nil && self.openSession !== session && self.project?.id == start.id && self.revision >= 0 }
        check("reopening the same project leaves no live marks", ok && reopened && p.target == nil && p.rings.isEmpty && timeline.highlight.isEmpty && agentPill.isHidden, "")
        timeline.zoomToFit()
    }

    private func testAgentEdge(_ check: (String, Bool, String) -> Void, _ agent: EditContext) async throws {
        guard let window, let sv = timeline.scrollView else { return check("a window for the edge mark", false, "") }
        let frame = window.frame, v = presence.view
        defer { window.setFrame(frame, display: true); timeline.zoomToFit() }
        resize(width: 960, height: nil)
        timeline.pixelsPerSecond = 100
        sv.contentView.scroll(to: .zero)
        let person = timeline.playhead
        try await EditContext.$current.withValue(agent) {
            _ = try await call("edit.begin", ["title": .string("An ending")])
            _ = try await call("marker.add", ["time": .number(60)])
        }
        _ = await until { v.edge == .right && v.picture.alpha == 1 }
        guard let old = v.target else { return check("a reachable edge mark", false, "") }
        let edge = v.edgeRect(v.picture) ?? .zero
        check("the edge mark stays off the names of markers", edge.maxY <= v.picture.top + TimelineView.timesHeight, "\(edge)")
        let corner = AgentPresenceView.Picture(head: v.bounds.maxX, person: v.bounds.maxX - 18, alpha: 1)
        let area = v.areas(corner).first ?? .zero
        check("The hollow head redraws in full near the right edge", area.minX <= v.bounds.maxX - 39 && area.maxX >= v.bounds.maxX, "\(area)")
        let label = timeline.convert(NSRect(x: edge.minX - 38, y: edge.minY, width: 35, height: 12), from: v)
        check("The edge arrow reserves even its background before a label is drawn", !timeline.fitsBesideArrow(label), "\(label)")
        // The window stops at the screen edge. Measure the space the timeline actually gained.
        let width = sv.contentView.bounds.width
        resize(width: 1600, height: nil)
        let ok = await until {
            let growth = sv.contentView.bounds.width - width
            guard growth > 0, let mark = v.target else { return false }
            return abs(mark.midX - old.midX - growth) < 1
        }
        func hit(_ rect: NSRect) -> NSView? { v.hitTest(v.convert(NSPoint(x: rect.midX, y: rect.midY), to: v.superview)) }
        let mark = v.target ?? .zero
        check("a resize moves the edge and its hit area together", ok && hit(old) == nil && hit(mark) === v && abs(v.bounds.maxX - mark.maxX - 2) < 1, "\(old) to \(mark)")
        let point = timeline.convert(NSPoint(x: mark.midX, y: mark.midY), from: v)
        hit(mark)?.mouseDown(with: mouse(.leftMouseDown, point))
        func there() -> Bool { v.edge == nil && v.target == nil && timeline.visibleTimes.start.seconds <= 60 && timeline.visibleTimes.end.seconds >= 60 }
        let reached = await until { there() }
        check("Moving the arrow away restores the ruler label", timeline.fitsBesideArrow(label), "")
        sv.contentView.scroll(to: .zero)
        _ = await until { v.edge == .right }
        agentPill.clickWords()
        let again = await until { there() }
        check("the edge and pill both reveal a distant marker without seeking", reached && again && person == timeline.playhead, "\(timeline.visibleTimes)")
    }
}

private extension EditorSession {
    // All three writes in one actor turn, so the window can only read the result.
    func mixedEdits(_ a: EntityID, _ b: EntityID, _ c: EntityID, _ agent: EditContext) throws -> Int {
        try EditContext.$current.withValue(EditContext(author: Author(kind: .agent, name: "Other", id: "other"))) {
            _ = try apply([SetClipAudio(ids: [b], gainDB: -4)])
        }
        try apply([SetClipAudio(ids: [a], gainDB: -8)])
        return try EditContext.$current.withValue(agent) {
            beginRun("Third shot")
            return try apply([SetClipAudio(ids: [c], gainDB: -2)]).revision
        }
    }
}

private extension AgentPresenceView {
    /// Sample the two sides of the actual painted outline. No ring lends it a stroke.
    func skyAtZero() -> Bool {
        let x = TimelineView.headerWidth, area = NSRect(x: x - 8, y: picture.top, width: 16, height: 20)
        guard let rep = bitmapImageRepForCachingDisplay(in: area) else { return false }
        cacheDisplay(in: area, to: rep)
        func sky(_ column: Int) -> Bool {
            (0..<rep.pixelsHigh).contains { y in
                guard let c = rep.colorAt(x: column, y: y)?.usingColorSpace(.sRGB) else { return false }
                return c.alphaComponent > 0.5 && c.blueComponent > c.redComponent + 0.25
            }
        }
        return (0..<rep.pixelsWide / 4).contains(where: sky) && (rep.pixelsWide * 3 / 4..<rep.pixelsWide).contains(where: sky)
    }
}
