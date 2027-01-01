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
        timeline.select([])
        timeline.zoomToFit()
        let person = (timeline.playhead, timeline.selection, timeline.scrollView?.contentView.bounds.origin)
        let told = p.announced

        try await asAgent("edit.begin", ["title": .string("Tighten the cut")])
        try await asAgent("clip.trim", ["id": .string(b.id.raw), "edge": .string("end"), "by": .number(-0.5), "mode": .string("ripple")])
        var ok = await until { p.isLive && near(p.target, b.end - Time(seconds: 0.5)) }
        check("an agent's change moves its playhead to where it landed", ok, "\(p.target ?? -1) for \(b.end.seconds - 0.5)")
        check("and not the person's playhead, selection or scroll, and nothing plays",
              timeline.playhead == person.0 && timeline.selection == person.1 && timeline.scrollView?.contentView.bounds.origin == person.2 && !runtime.player.isPlaying, "")
        check("the clip it changed is ringed", p.rings[b.id] != nil, "\(p.rings.keys.sorted())")
        check("the pill names the change as History does", agentPill.said.contains("Trim or extend a clip"), agentPill.said)

        try await asAgent("clip.setAudio", ["ids": .array([.string(a.id.raw)]), "gainDB": .number(-3)])
        ok = await until { near(p.target, a.start) }
        check("the next change glides there in 120 to 180 ms", ok && (0.12...0.18).contains(p.lastGlide), "\(p.lastGlide)")
        check("VoiceOver is told once per run, not per change", p.announced == told + 1, "\(p.announced - told)")
        ok = await until(2) { p.ringAlpha(b.id, now()) == 0 && p.ringAlpha(a.id, now()) == 0 && p.view.picture.rings.isEmpty }
        check("the rings let go after about a second", ok, "")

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
            ok = await until { await session.revision > r && p.run != nil }
            let waits = ok && p.target == before && p.rings[c.id] == nil && p.view.picture.rings.isEmpty && p.headAlpha(now()) <= AgentPresence.underDrag + 0.01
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
        ok = await until(p.quiet + 2) { p.run == nil && p.headTime(now()) == nil }
        check("when the agent goes quiet its playhead goes away", ok && agentPill.doing == nil, agentPill.said)
        try await asAgent("clip.setAudio", ["ids": .array([.string(a.id.raw)]), "gainDB": .number(-1)])
        _ = await until { p.isLive }
        _ = try await call("clip.setAudio", ["ids": .array([.string(a.id.raw)]), "gainDB": .number(0)])
        ok = await until(1) { p.run == nil }
        check("a change by the person ends the agent's run at once", ok, "")
        _ = await until(1) { p.headTime(now()) == nil }
        try await EditContext.$current.withValue(agent) { _ = try await call("timeline.get", [:]) }
        try? await Task.sleep(nanoseconds: 300_000_000)
        check("an agent that only reads shows nothing", !p.isLive && p.headTime(now()) == nil, "")

        _ = try await call("history.revertTo", ["revision": .number(Double(r0))])
        _ = await until { self.timeline.project?.tracks == start.tracks }
        timeline.zoomToFit()
    }
}
