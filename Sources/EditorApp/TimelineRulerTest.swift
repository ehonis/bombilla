import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    func testPinnedRuler(_ check: (String, Bool, String) -> Void) async throws {
        let t = timeline
        guard let scroller = t.scrollView?.contentView else { return }
        let time = Time(seconds: 6)
        let extras = (1...5).map { AddTrack(kind: .overlay, name: "Layer \($0)") } + [AddTrack(kind: .audio)]
        guard await perform(extras, in: openSession) else { return check("tracks to scroll", false, "") }
        _ = try await call("marker.add", ["time": .number(6), "name": .string("Beat")])
        _ = await until { t.project?.markers.contains { $0.name == "Beat" } == true }
        func renameTracks() {
            for kind in [TrackKind.main, .overlay, .audio] {
                guard let r = t.rows.first(where: { $0.track.kind == kind }) else { return check("a \(kind) row", false, "") }
                let y = r.y + r.height / 2 - 11
                scroller.scroll(to: NSPoint(x: 0, y: min(t.bounds.height - scroller.bounds.height, max(0, y - 90))))
                let point = NSPoint(x: t.visibleRect.minX + 30, y: y)
                t.mouseDown(with: mouse(.leftMouseDown, point, clicks: 2))
                let field = InlineRename.current?.field
                check("renaming \(kind) covers its name at height \(r.height)", field?.frame.midY == y && field?.stringValue == r.track.name, "\(String(describing: field?.frame))")
                InlineRename.current?.cancel()
                t.mouseUp(with: mouse(.leftMouseUp, point))
            }
        }
        renameTracks()
        t.resizing = Dictionary(uniqueKeysWithValues: t.rows.map { ($0.track.id.raw, TimelineView.tallest) })
        t.relayoutRows()
        renameTracks()
        scroller.scroll(to: NSPoint(x: 0, y: min(90, t.bounds.height - scroller.bounds.height)))
        let top = t.visibleRect.minY
        check("track controls stay by the middle of a tall header", t.rows.allSatisfy { row in
            t.headerButtons(row).allSatisfy { abs($0.1.midY - (row.y + row.height / 2 + 10)) < 1 }
        }, "")
        let scrub = HandDrag(self, at: NSPoint(x: t.x(Time(seconds: 1)), y: top + 18))
        check("the times still scrub over lower tracks", top > 0 && t.isScrubbing, "\(top)")
        scrub.letGo()
        let prior = t.playhead
        HandDrag(self, at: NSPoint(x: 15, y: top + 10)).letGo()
        check("the ruler corner leaves the playhead alone", t.playhead == prior && prior > .zero, "")
        comeForward()
        let menu = t.menu(for: mouse(.rightMouseDown, NSPoint(x: t.x(time), y: top + 10)))
        if let item = menu?.item(withTitle: "Comment Here…"), let action = item.action {
            NSApp.sendAction(action, to: item.target, from: item)
        }
        let shown = await until { CommentPopover.current?.didShow == true }
        check("Comment Here opens on the scrolled ruler", shown && t.visibleRect.contains(t.commentAnchorRect(at: time)), "")
        CommentPopover.closeActive()
        _ = await until { !CommentPopover.isShown }
        t.markedRange = (Time(seconds: 2), Time(seconds: 5))
        let grip = HandDrag(self, at: NSPoint(x: t.x(Time(seconds: 2)) + 5, y: top + 7))
        grip.go(by: 40, 0, .control)
        check("the pinned range grip moves the mark", t.markedRange?.start == Time(seconds: 3), "")
        grip.letGo()
        let marker = HandDrag(self, at: NSPoint(x: t.x(time) + 2, y: top + 31))
        if case .marker = t.drag { check("a marker can be taken on the pinned ruler", true, "") }
        else { check("a marker can be taken on the pinned ruler", false, "") }
        marker.letGo()
        _ = await until(10) { t.pendingSeek == nil }
        check("the ruler prints complete quarter seconds", TimelineView.short(1.25, 0.25) == "0:01.25", "")
        t.markedRange = nil
        scroller.scroll(to: .zero)
        t.resizing = nil
        t.relayoutRows()
        _ = try await call("history.undo", [:])
        _ = try await call("history.undo", [:])
        _ = await until { t.rows.count == 2 }
    }
}
