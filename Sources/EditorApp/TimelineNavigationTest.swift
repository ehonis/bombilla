import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    /// Use the actual inspector buttons, with a different source rate from the project.
    func testSlipButtons(_ p: Project, _ id: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        guard let clip = clip(p, id), let i = p.media.firstIndex(where: { $0.id == clip.asset }) else { return }
        func button(_ title: String, in view: NSView) -> NSButton? {
            if let b = view as? NSButton, b.title == title { return b }
            for child in view.subviews { if let b = button(title, in: child) { return b } }
            return nil
        }
        for rate in [24, 30, 60] {
            var source = p
            source.media[i].info.video?.frameRate = Double(rate)
            let panel = ClipInspectorView(frame: .zero)
            panel.owner = self
            panel.update(project: source, selection: [id])
            panel.rebuild()
            for direction in [1, -1] {
                let title = direction == 1 ? "+1f" : "−1f"
                let name = "\(title) slips one frame of a \(rate) fps source"
                guard let b = button(title, in: panel) else { check(name, false, "button missing"); continue }
                let before = await runtime.editor.session?.revision
                b.sendAction(b.action, to: b.target)
                let changed = await until { await self.runtime.editor.session?.revision != before }
                let delta = (self.clip(await currentProject(), id)?.sourceStart ?? .zero) - clip.sourceStart
                check(name, changed && delta == Time(seconds: Double(direction) / Double(rate)), "\(delta.ticks) ticks")
                if changed { _ = try await call("history.undo", [:]) }
                _ = await until { self.timeline.project?.tracks == p.tracks }
            }
        }
    }

    func testNavigation(_ p: Project, _ id: EntityID, _ main: EntityID, _ check: (String, Bool, String) -> Void) async {
        let t = timeline
        guard let scroll = t.scrollView?.contentView else { return }
        let original = t.pps, time = t.playhead
        t.pixelsPerSecond = 400
        scroll.scroll(to: .zero)
        await runtime.player.seek(.zero)
        scroll.scroll(to: NSPoint(x: 1500, y: 0))
        let view = scroll.bounds.minX
        await EditContext.$current.withValue(EditContext(author: Author(kind: .agent, id: "navigation"))) {
            _ = try? await self.call("player.step", ["frames": .number(1)])
            check("an agent steps without scrolling", self.runtime.player.currentTime > .zero && scroll.bounds.minX == view, "\(scroll.bounds)")
            scroll.scroll(to: NSPoint(x: view, y: 0))
            _ = try? await self.call("player.jump", ["to": .string("start")])
            check("an agent jumps without scrolling", self.runtime.player.currentTime == .zero && scroll.bounds.minX == view, "\(scroll.bounds)")
        }
        // The head arrives first and the scroll a moment later. Each is waited for, so that the one of
        // End cannot come after the manual scroll: the step would have nothing left to reveal.
        func revealed() -> Bool { abs(t.visibleRect.maxX - t.x(t.playhead) - 40) <= 1 }
        scroll.scroll(to: .zero)
        press(119, "", [])
        let end = await until { t.playhead == p.duration && revealed() }
        check("End reveals the paused head with space after it", end, "head at \(t.playhead.seconds) of \(p.duration.seconds) s, \(t.visibleRect)")
        scroll.scroll(to: .zero)
        press(123, "", [])
        let stepped = await until { t.playhead != p.duration && revealed() }
        check("a step reveals the head again after a manual scroll", stepped, "head at \(t.playhead.seconds) s, \(t.visibleRect)")
        scroll.scroll(to: NSPoint(x: 100, y: 0))
        func middle() -> CGFloat { (t.visibleRect.midX - t.header / 2) / t.pps }
        let center = middle()
        t.zoom(by: 1.5)
        check("zoom holds the visible middle when the head is elsewhere", abs(middle() - center) < 0.005, "\(middle()) vs \(center)")
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: 35, wheel3: 0)!
        event.flags = .maskCommand
        let scale = t.pps
        t.scrollWheel(with: NSEvent(cgEvent: event)!)
        check("sideways ⌘ scroll leaves the scale alone", t.pps == scale, "\(t.pps)")
        let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0)!
        wheel.flags = .maskCommand
        let precise = NSEvent(cgEvent: wheel)!
        t.scrollWheel(with: precise)
        check("precise ⌘ scroll scales with the vertical distance", abs(t.pps - scale * exp(precise.scrollingDeltaY * 0.012)) < 0.01, "\(t.pps)")
        t.pixelsPerSecond = original
        scroll.scroll(to: .zero)
        await runtime.player.seek(time)
        guard let at = t.point(at: Time(seconds: 1), track: main), let cut = clip(p, id)?.end else { return }
        t.mouseMoved(with: mouse(.mouseMoved, at))
        check("a movable clip offers an open hand", NSCursor.current == .openHand, "")
        let d = HandDrag(self, at: at)
        d.go(by: 20, 0)
        check("moving the clip closes the hand", NSCursor.current == .closedHand, "")
        d.cancel()
        check("Escape restores the hand over the clip", NSCursor.current == .openHand, "")
        let edge = HandDrag(self, at: NSPoint(x: t.x(cut) - 2, y: at.y))
        for (keys, name) in [(NSEvent.ModifierFlags(), "Ripple"), (.option, "Trim"), (.command, "Roll")] {
            edge.go(NSPoint(x: t.x(cut - Time(seconds: 0.5)), y: at.y), keys)
            check("the trim is named \(name)", t.plan?.label.hasPrefix(name + " ") == true, t.plan?.label ?? "")
        }
        edge.cancel()
    }
}
