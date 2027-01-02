import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    func testShotFootage(_ first: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        guard let original = project, let asset = original.media.first(where: { $0.info.video != nil && !$0.isImage && $0.info.duration.seconds >= 34 }),
              let last = original.plan.last?.id else { return check("source for two shots", false, "") }
        let initial = revision, link = footagePlace.link
        func button(_ name: String) { (planPanel.controls[name] as? NSButton)?.performClick(nil) }
        planPanel.show(card: last)
        await chooseTake("Find in Footage…")
        check("Find footage carries the shot number into This project", here == .footage && link.shot == last && link.add.title == "Attach to shot 2" && footagePlace.card.projectShown, link.add.title)
        go(to: .edit, tab: "Media")
        go(to: .footage)
        check("a visit to Edit keeps the same shot in Footage", link.shot == last && !link.isHidden, link.add.title)
        link.find(first)
        check("another search replaces the shot", link.shot == first && link.add.title == "Attach to shot 1", link.add.title)
        link.find(last)
        link.cancel.performClick(nil)
        check("Cancel returns to the same card with no change", here == .plan && planPanel.open == last && project == original && link.shot == nil, here.rawValue)
        await perform([MarkMedia(id: asset.id, from: Time(seconds: 7), to: Time(seconds: 9)),
                       AttachToCard(card: first, media: asset.id, from: Time(seconds: 2), to: Time(seconds: 5))], in: openSession)
        await chooseTake("Find in Footage…")
        mediaPanel.select([asset.id])
        go(to: .edit)
        go(to: .footage)
        check("the selected take regains the keyboard after Edit", window?.firstResponder === footagePlace.card.browser.grid, "")
        check("Attach and Return name the same shot", link.add.isEnabled && footagePlace.actions.last?.isHidden == true && footagePlace.card.note.stringValue.contains("Return attaches to shot 2"), footagePlace.card.note.stringValue)
        let start = revision
        comeForward()
        press(36, "\r", [])
        let attached = await until { self.here == .plan && self.planPanel.open == last && self.project?.plan.last?.takes.first?.from == Time(seconds: 7) }
        press(36, "\r", [], again: true)
        try await Task.sleep(for: .milliseconds(150))
        check("Return attaches once, comes back to the card and ignores repeats",
              attached && revision == start + 1 && here == .plan && link.shot == nil && project?.plan.last?.takes.count == 1, here.rawValue)
        check("Attach returns the marked range to its card without cutting", attached && project?.plan.last?.takes.first?.to == Time(seconds: 9) && project?.tracks == original.tracks, here.rawValue)
        for shot in project?.plan ?? [] {
            guard let take = shot.takes.first else { continue }
            go(to: .plan, tab: "Board")
            planPanel.show(card: shot.id)
            let before = project, start = revision
            button("take.add.\(take.id)")
            let added = await until { self.here == .edit && self.revision > start }
            let c = timeline.selection.first.flatMap { clip(project, $0) }
            check("Add at playhead selects the exact take for \(shot.what)", added && timeline.selection.count == 1 && c?.card == shot.id && c?.sourceStart == take.from && c?.sourceEnd == take.to && revision == start + 1, "\(String(describing: c))")
            guard added else { break }
            go(to: .plan)
            check("a shot in the cut keeps Go to clips", planPanel.controls["card.go"] != nil, shot.what)
            _ = try await call("history.undo", [:])
            check("one undo restores the cut for \(shot.what)", await until { self.project == before }, "")
        }
        try await testTakeAtPlayhead(check)
        // Undo the attachment and the setup. Undo itself also advances the revision.
        if attached { _ = try await call("history.undo", [:]) }
        if revision > initial { _ = try await call("history.undo", [:]) }
        _ = await until { self.project == original }
        go(to: .plan, tab: "Board")
        try await testShotSearch(last, asset.id, check)
        await testFootageFocus(asset.id, check)
    }

    /// Picks an item of the open shot's "Add take" menu, whose title may go on with a count.
    func chooseTake(_ title: String) async {
        guard let menu = await steady({ self.planPanel.controls["card.file"] as? NSPopUpButton }) else { return }
        if let menu = menu.menu { menu.delegate?.menuNeedsUpdate?(menu) }
        guard let item = menu.itemArray.first(where: { $0.title == title || $0.title.hasPrefix(title + " (") }), item.isEnabled else { return }
        menu.select(item)
        menu.sendAction(menu.action, to: menu.target)
    }
}
