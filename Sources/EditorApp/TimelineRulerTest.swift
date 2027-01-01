import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    func testPinnedRuler(_ check: (String, Bool, String) -> Void) async throws {
        let t = timeline
        guard let scroller = t.scrollView?.contentView else { return }
        let time = Time(seconds: 6)
        _ = try await call("marker.add", ["time": .number(6), "name": .string("Beat")])
        _ = await until { t.project?.markers.contains { $0.name == "Beat" } == true }
        t.resizing = Dictionary(uniqueKeysWithValues: t.rows.map { ($0.track.id.raw, TimelineView.tallest) })
        t.relayoutRows()
        scroller.scroll(to: NSPoint(x: 0, y: min(90, t.bounds.height - scroller.bounds.height)))
        let top = t.visibleRect.minY
        check("track controls stay by the middle of a tall header", t.rows.allSatisfy { row in
            t.headerButtons(row).allSatisfy { abs($0.1.midY - (row.y + row.height / 2 + 10)) < 1 }
        }, "")
        let scrub = HandDrag(self, at: NSPoint(x: t.x(Time(seconds: 1)), y: top + 18))
        check("the times still scrub over lower tracks", top > 0 && t.isScrubbing, "\(top)")
        scrub.letGo()
        t.markedRange = (Time(seconds: 2), Time(seconds: 5))
        let grip = HandDrag(self, at: NSPoint(x: t.x(Time(seconds: 2)) + 5, y: top + 7))
        grip.go(by: 40, 0, .control)
        check("the pinned range grip moves the mark", t.markedRange?.start == Time(seconds: 3), "")
        grip.letGo()
        let marker = HandDrag(self, at: NSPoint(x: t.x(time) + 2, y: top + 31))
        if case .marker = t.drag { check("a marker can be taken on the pinned ruler", true, "") }
        else { check("a marker can be taken on the pinned ruler", false, "") }
        marker.letGo()
        check("the ruler prints complete quarter seconds", TimelineView.short(1.25, 0.25) == "0:01.25", "")
        t.markedRange = nil
        scroller.scroll(to: .zero)
        t.resizing = nil
        t.relayoutRows()
        _ = try await call("history.undo", [:])
    }
}
