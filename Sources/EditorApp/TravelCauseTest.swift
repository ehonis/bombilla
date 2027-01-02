import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// What a panel says and shows when something is refused or can't work: the
/// choice goes back, a cause is named only when it is known, and what was
/// meant for one project never reaches another.
extension MainWindowController {
    /// Chosen in the menu like with the mouse, and sent.
    private func choose(_ i: Int, in menu: NSPopUpButton) {
        menu.selectItem(at: i)
        menu.sendAction(menu.action, to: menu.target)
    }

    // MARK: whose grade shows

    func testTitleOverGrade(_ ids: [EntityID], _ session: EditorSession, _ check: Check) async throws {
        guard let c = clip(project, ids[0]) else { return }
        go(to: .color, tab: "Grade")
        _ = try await own("player.seek", ["time": .number(c.start.seconds + 0.2)])
        _ = try await own("layer.create", ["engine": .string("text"), "id": .string("travel_title"), "name": .string("Title"), "values": .object(["text": .string("Travel")])])
        var day = Look(id: "travel_day", name: "Day"), night = Look(id: "travel_night", name: "Night")
        (day.exposure, night.exposure) = (20, -20)
        let title: EntityID = "travel_title_clip", length = Time.min(c.duration, Time(seconds: 1))
        await perform([AddTrack(kind: .overlay, id: "travel_over"), AddClip(track: "travel_over", asset: "travel_title", start: c.start, sourceDuration: length, id: title),
                       PutLook(look: day), PutLook(look: night), AssignLook(look: day.id, clips: [ids[0]])], in: session)
        _ = await until { self.clip(self.project, title) != nil && self.look(of: ids[0])?.id == day.id }
        func note() -> String { inspector.allSubviews.compactMap { $0 as? NSTextField }.first { $0.stringValue.hasPrefix("These clips have different grades.") && !$0.isHiddenOrHasHiddenAncestor }?.stringValue ?? "" }
        await pick([ids[0], title])
        _ = await until { self.inspector.shownLook?.id == day.id }
        await pause(0.2)
        check("Graded footage with a plain title over it has no note about different grades", inspector.shownLook?.id == day.id && note().isEmpty, "“\(note())”")
        await perform([AssignLook(look: night.id, clips: [title])], in: session)
        check("With a grade of the title's own it has", await until { !note().isEmpty }, "")
    }
}
