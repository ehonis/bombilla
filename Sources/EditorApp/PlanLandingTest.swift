import AppKit
import EditorCore

extension MainWindowController {
    func testCardLanding(_ check: (String, Bool, String) -> Void) async throws {
        guard let start = await currentProject(), let main = start.tracks.first(where: { $0.kind == .main }),
              let take = start.plan.last?.takes.first, let scroll = timeline.scrollView?.contentView,
              await until(3, { self.planStrip.plan.rows.map(\.card.id) == start.plan.map(\.id) }),
              let destination = timeline.point(at: .zero, track: main.id) else {
            return check("a take to drag down", false, "")
        }
        // The earlier picture tests can leave several layers above Main.
        let origin = scroll.bounds.origin
        defer { scroll.scroll(to: origin) }
        scroll.scroll(to: NSPoint(x: 0, y: max(0, destination.y - (scroll.bounds.height + timeline.rulerHeight) / 2)))
        let to = NSPoint(x: destination.x + 12, y: destination.y)
        func down(_ i: Int, to point: NSPoint) {
            let box = planStrip.rect(of: planStrip.plan.rows[i])
            planStrip.mouseDown(with: mouse(.leftMouseDown, NSPoint(x: box.midX, y: box.midY), in: planStrip))
            planStrip.mouseDragged(with: mouse(.leftMouseDragged, point))
        }
        // An excursion above or below the strip can still end in a reorder.
        for y in [CGFloat(-30), planStrip.bounds.maxY + 30] {
            let from = planStrip.rect(of: planStrip.plan.rows[1]), first = planStrip.rect(of: planStrip.plan.rows[0])
            let back = NSPoint(x: first.minX + 2, y: first.midY)
            planStrip.mouseDown(with: mouse(.leftMouseDown, NSPoint(x: from.midX, y: from.midY), in: planStrip))
            planStrip.mouseDragged(with: mouse(.leftMouseDragged, NSPoint(x: from.midX, y: y), in: planStrip))
            planStrip.mouseDragged(with: mouse(.leftMouseDragged, back, in: planStrip))
            let cleared = timeline.drop == nil && timeline.plan == nil && planStrip.drag?.placing == false
            planStrip.mouseUp(with: mouse(.leftMouseUp, back, in: planStrip))
            let reordered = await until(1) { self.timeline.project?.plan.first?.id == start.plan.last?.id }
            check("returning from \(y < 0 ? "above" : "below") the strip reorders the card", cleared && reordered, "")
            if reordered { _ = try await call("history.undo", [:]) }
            _ = await until { self.planStrip.plan.rows.map(\.card.id) == start.plan.map(\.id) }
        }
        down(1, to: to)
        let preview = timeline.plan
        check("a single take needs no number", preview?.note.contains("Take ") == false, preview?.note ?? "")
        let placed = preview?.project.tracks.first(where: { $0.id == main.id })?.clips.first { $0.id == preview?.lead }
        check("dragging a card down previews its marked take", placed?.asset == take.asset && placed?.sourceStart == take.from && placed?.sourceDuration == take.to - take.from, "\(to) in \(timeline.visibleRect), \(preview?.note ?? "no preview")")
        planStrip.mouseUp(with: mouse(.leftMouseUp, to))
        let landed = await until { self.timeline.plan == nil && self.timeline.project?.tracks == preview?.project.tracks }
        check("the take lands without a reorder", landed && placed != nil && timeline.project?.plan == start.plan, "")
        if await currentProject() != start { _ = try await call("history.undo", [:]) }
        _ = await until { self.timeline.project?.tracks == start.tracks }
        let card = start.plan[1]
        _ = try await call("plan.attach", ["card": .string(card.id.raw), "media": .string(take.asset.raw), "from": .number(0), "to": .number(1)])
        _ = await until { self.planStrip.plan.rows.last?.card.takes.count == 2 }
        down(1, to: to)
        check("the card names the accepted take being placed", timeline.plan?.note.contains("Take 1 of 2") == true, timeline.plan?.note ?? "")
        planStrip.cancelCard()
        _ = try await call("history.undo", [:])
        _ = await until { self.timeline.project?.plan == start.plan }
        let away = NSPoint(x: timeline.visibleRect.maxX - 12, y: destination.y)
        down(0, to: away)
        planStrip.mouseUp(with: mouse(.leftMouseUp, away))
        check("an empty card asks for footage and leaves the plan alone", message?.0 == "Attach footage first" && timeline.drop == nil && timeline.project?.plan == start.plan, message?.0 ?? "")
    }
}
