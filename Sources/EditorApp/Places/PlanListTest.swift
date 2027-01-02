import AppKit
import EditorCore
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
        try await testShootOrder(check)
    }

    func testShootOrder(_ check: (String, Bool, String) -> Void) async throws {
        let place = planPlace, board = place.board
        let ids = (1...5).map { EntityID("shot_\($0)") }
        await perform(ids.map { AddCard(what: $0.raw, id: $0) }, in: openSession)
        place.tab = "On the day"
        place.remaining.performClick(nil)
        planPanel.show(card: ids[2])
        comeForward()
        window?.makeFirstResponder(board)
        press(49, " ", [])
        check("Space selects the shot that takes the third place", await until { board.order.count == 4 && board.selected == ids[3] }, "\(board.order)")
        press(49, " ", [])
        check("the next Space checks off the fourth shot", await until { board.order == [0, 1, 4] && board.selected == ids[4] }, "\(board.order)")
        press(49, " ", [])
        check("Space on the last shot selects the new last", await until { board.order == [0, 1] && board.selected == ids[1] }, "\(board.order)")
        _ = try await call("history.undo", [:])
        _ = await until { board.order.count == 3 }
        _ = try await call("plan.update", ["id": .string(ids[1].raw), "shotOnDay": .bool(true)])
        check("a shot checked off elsewhere leaves its neighbor selected", await until { board.order == [0, 4] && board.selected == ids[4] }, "\(board.order)")
        await perform([UpdateCard(id: ids[2], shotOnDay: false)], in: openSession)
        planPanel.show(card: ids[2])
        _ = try await call("history.undo", [:])
        check("when undo hides a shot, its successor is selected", await until { board.order == [0, 4] && board.selected == ids[4] }, "\(board.order)")
        place.remaining.performClick(nil)
        place.tab = "Board"
        // Stop at the empty board, even if a key did not arrive.
        for _ in 0..<5 {
            guard await currentProject()?.plan.isEmpty == false else { break }
            _ = try await call("history.undo", [:])
        }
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
