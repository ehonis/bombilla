import AppKit
import EditorKit

extension MainWindowController {
    func testFirstShot(_ check: (String, Bool, String) -> Void) async throws {
        let start = planPlace.start
        window?.contentView?.layoutSubtreeIfNeeded()
        func click(_ point: NSPoint) {
            start.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: start.convert(point, to: nil),
                                                     modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        let rev = revision
        click(NSPoint(x: 3, y: 3))
        try await Task.sleep(for: .milliseconds(150))
        check("blank space beside the dashed card does nothing", revision == rev, "\(revision)")
        click(NSPoint(x: start.cardRect.midX, y: start.cardRect.midY))
        let made = await until { self.project?.plan.count == 1 }
        check("clicking the dashed card creates a shot", made && revision == rev + 1, "\(revision)")
        if made { _ = try await call("history.undo", [:]) }
        _ = await until { self.planPanel.plan.rows.isEmpty }
    }

    func testShootList(_ check: (String, Bool, String) -> Void) {
        let place = planPlace, board = place.board
        let numbers = place.heading?.numbers ?? ""
        check("the filming list counts checks separately from coverage", numbers.contains("1 to shoot · 1 checked off"), numbers)
        place.remaining.performClick(nil)
        check("To shoot hides covered rows without renumbering", board.order == [1] && board.rows[1].number == 2, "\(board.order)")
        place.remaining.performClick(nil)
        check("turning off To shoot restores every row", board.order.count == 2, "\(board.order)")
    }
}
