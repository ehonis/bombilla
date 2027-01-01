import AppKit
import EditorCore

extension MainWindowController {
    func testCardLanding(_ check: (String, Bool, String) -> Void) async throws {
        guard let start = await currentProject(), let main = start.tracks.first(where: { $0.kind == .main }),
              let take = start.plan.last?.takes.first, let destination = timeline.point(at: .zero, track: main.id) else {
            return check("a take to drag down", false, "")
        }
        timeline.scrollView?.contentView.scroll(to: .zero)
        let to = NSPoint(x: destination.x + 12, y: destination.y)
        func down(_ i: Int, to point: NSPoint) {
            let box = planStrip.rect(of: planStrip.plan.rows[i])
            planStrip.mouseDown(with: mouse(.leftMouseDown, NSPoint(x: box.midX, y: box.midY), in: planStrip))
            planStrip.mouseDragged(with: mouse(.leftMouseDragged, point))
        }
        down(1, to: to)
        let preview = timeline.plan
        let first = preview?.project.tracks.first(where: { $0.id == main.id })?.clips.first
        check("dragging a card down previews its marked take", first?.asset == take.asset && first?.sourceStart == take.from && first?.sourceDuration == take.to - take.from, preview?.note ?? "")
        planStrip.mouseUp(with: mouse(.leftMouseUp, to))
        let landed = await until { self.timeline.plan == nil && self.timeline.project?.tracks == preview?.project.tracks }
        check("the take lands without a reorder", landed && timeline.project?.plan == start.plan, "")
        if await currentProject() != start { _ = try await call("history.undo", [:]) }
        _ = await until { self.timeline.project?.tracks == start.tracks }
        let away = NSPoint(x: timeline.visibleRect.maxX - 12, y: destination.y)
        down(0, to: away)
        planStrip.mouseUp(with: mouse(.leftMouseUp, away))
        check("an empty card asks for footage and leaves the plan alone", message?.0 == "Attach footage first" && timeline.drop == nil && timeline.project?.plan == start.plan, message?.0 ?? "")
    }
}
