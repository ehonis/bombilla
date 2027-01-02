import AppKit
import EditorCore
import EditorKit

/// From filmed shots to a cut: one take after another, and all of them with one button.
extension MainWindowController {
    /// Three shots with a take each, and one whose file is missing.
    func testShotsToCut(_ source: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        guard let before = project, let file = try? before.asset(source), let main = before.tracks.first(where: { $0.kind == .main })?.id else {
            return check("a file for three shots", false, "")
        }
        let mode = timelineSettings.landing
        let ids = (1...4).map { EntityID("cut_shot_\($0)") }
        let ranges: [(Double, Double)] = [(1, 3), (6, 7), (10, 13), (0, 1)]
        var lost = file
        (lost.id, lost.path, lost.name, lost.fingerprint, lost.marks) = (.random("media"), "/nowhere/Summit.mov", "Summit.mov", "lost", nil)
        await perform([AddMedia(assets: [lost])] + ids.enumerated().flatMap { i, id -> [any EditorCommand] in
            [AddCard(what: "Cut shot \(i + 1)", id: id), AttachToCard(card: id, media: i == 3 ? lost.id : file.id, from: Time(seconds: ranges[i].0), to: Time(seconds: ranges[i].1))]
        } + [AddCard(what: "Not filmed", id: "cut_shot_5")], in: openSession)
        _ = await until { self.mediaPanel.places[lost.id] == .missing && self.planPanel.plan.rows.contains { $0.card.id == "cut_shot_5" } }
        guard let set = project else { return }
        func clips() -> [Clip] { project?.tracks.first { $0.id == main }?.clips ?? [] }
        func back(to p: Project) async throws {
            for _ in 0..<8 where project != p { _ = try await call("history.undo", [:]); _ = await until(1) { self.project == p } }
        }

        // Each take goes behind the one before it, whatever is on the track there.
        for way in [Landing.Mode.makeRoom, .overwrite] {
            try runtime.editor.settings.update { $0.timeline.landing = way }
            go(to: .edit)
            let start = Time(seconds: 1)
            timeline.go(to: start)
            var heads = [start]
            for id in ids.prefix(3) {
                go(to: .plan, tab: "Board")
                planPanel.show(card: id)
                guard let take = project?.plan.first(where: { $0.id == id })?.takes.first?.id else { break }
                (planPanel.controls["take.add.\(take)"] as? NSButton)?.performClick(nil)
                let end = heads.last! + Time(seconds: ranges[ids.firstIndex(of: id)!].1 - ranges[ids.firstIndex(of: id)!].0)
                _ = await until { self.here == .edit && self.timeline.playhead == end }
                heads.append(timeline.playhead)
            }
            let three = clips().filter { c in ids.prefix(3).contains { $0 == c.card } }
            let whole = zip(three, ranges).allSatisfy { $0.sourceStart == Time(seconds: $1.0) && $0.sourceEnd == Time(seconds: $1.1) }
            check("three takes added one after another stand in that order (\(way.rawValue))",
                  three.map(\.card) == ids.prefix(3).map { $0 } && whole && three.map(\.start) == Array(heads.prefix(3)),
                  "\(three.map { [$0.start.seconds, $0.sourceStart.seconds, $0.sourceEnd.seconds] }) heads \(heads.map(\.seconds))")
            check("the playhead is behind the last take and in view (\(way.rawValue))", timeline.playhead == three.last?.end
                  && timeline.visibleRect.contains(NSPoint(x: timeline.xPosition(timeline.playhead), y: timeline.visibleRect.midY)), "\(timeline.playhead.seconds)")
            _ = try await call("history.undo", [:])
            check("undo takes the playhead back before the last take (\(way.rawValue))", await until { self.timeline.playhead == heads[2] }, "\(timeline.playhead.seconds)")
            try await back(to: set)
        }
        try runtime.editor.settings.update { $0.timeline.landing = mode }

        // The same with one button, in one step, at the end.
        go(to: .plan, tab: "Board")
        let button = planPlace.toCut.button
        check("Plan says how many shots can go in, and names the missing file", button.title == "Add 3 shots to the cut" && button.look == .main
              && button.isEnabled && button.toolTip?.contains("Summit.mov is missing") == true, "\(button.title), \(button.toolTip ?? "")")
        let end = clips().last?.end, step = revision
        comeForward()
        await Hands.click(button)
        let went = await until { self.here == .edit && self.timeline.playhead == clips().last?.end && self.revision > step }
        let added = clips().filter { $0.card != nil && ids.contains($0.card!) }
        check("one press puts every filmed shot at the end, in order, in one undo step",
              went && revision == step + 1 && added.map(\.card) == ids.prefix(3).map { $0 } && added.first?.start == end
                && zip(added, ranges).allSatisfy { $0.sourceStart == Time(seconds: $1.0) && $0.sourceEnd == Time(seconds: $1.1) }, "\(added.map(\.start.seconds))")
        check("Edit opens with the new clips selected, and the message says what is left",
              timeline.selection == Set(added.map(\.id)) && message?.0.contains("Summit.mov is missing") == true, message?.0 ?? "")
        go(to: .plan, tab: "Board")
        check("with all of them in, the button leads to Edit", await until { button.title == "Go to Edit" && button.isEnabled }, "\(button.title), \(button.isEnabled ? "on" : "off")")
        try await back(to: set)
        _ = await until { button.title == "Add 3 shots to the cut" }

        await perform([RemoveCards(ids: [ids[0], ids[1], ids[2]])], in: openSession)
        let inCut = planPanel.plan.rows.contains { $0.state == .inCut }
        let off = await until { button.toolTip?.hasPrefix("Summit.mov is missing. ") == true && button.isEnabled == inCut }
        check("with nothing to add the button is off and says why", off && button.toolTip?.contains(inCut ? "The other shots with footage are in the cut" : "Locate it in Footage first") == true, button.toolTip ?? "")
        try await back(to: before)
        check("the shots of this part are gone again", project == before, "")
    }

    /// The board's menu, files dropped beside the shots, Edit › Delete, and the list for the day.
    func testShotMenu(_ source: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        guard let before = project, let file = try? before.asset(source) else { return }
        let board = planPlace.board, ids = [EntityID("menu_a"), "menu_b"]
        await perform([AddCard(what: "Door", shot: "wide", camera: "35 mm", length: Time(seconds: 3), id: ids[0]), AddCard(what: "Hill", id: ids[1]),
                       AttachToCard(card: ids[1], media: file.id, from: .zero, to: Time(seconds: 2))], in: openSession)
        go(to: .plan, tab: "Board")
        _ = await until { board.rows.contains { $0.card.id == ids[1] } }
        window?.contentView?.layoutSubtreeIfNeeded()
        board.fit()
        func menu(_ id: EntityID) -> NSMenu? {
            guard let i = board.rows.firstIndex(where: { $0.card.id == id }) else { return nil }
            let r = board.frames[i]
            board.scrollToVisible(r)
            return board.menu(for: mouse(.rightMouseDown, NSPoint(x: r.midX, y: r.midY), in: board))
        }
        func choose(_ title: String, _ id: EntityID) {
            guard let m = menu(id), let i = m.items.firstIndex(where: { $0.title == title || $0.title.hasPrefix(title) }) else { return }
            m.performActionForItem(at: i)
        }
        let items = menu(ids[0])?.items.map(\.title) ?? []
        check("a shot's menu holds what can be done with it", ["Add at playhead", "Find footage…", "Must have", "Duplicate", "Remove"].allSatisfy(items.contains)
              && items.contains { $0.hasPrefix("Move left") }, "\(items)")
        check("only a shot with footage can be added from its menu", menu(ids[0])?.item(withTitle: "Add at playhead")?.isEnabled == false
              && menu(ids[1])?.item(withTitle: "Add at playhead")?.isEnabled == true, "")
        choose("Must have", ids[0])
        check("the menu marks a must have", await until { self.project?.plan.first { $0.id == ids[0] }?.mustHave == true }, "")
        choose("Duplicate", ids[0])
        let twice = await until { self.project?.plan.filter { $0.what == "Door" }.count == 2 }
        let doors = project?.plan.filter { $0.what == "Door" } ?? [], at = project?.plan.firstIndex { $0.id == ids[0] } ?? 0
        check("a duplicate stands beside its shot, with its words and no footage", twice && project?.plan[at + 1].what == "Door" && doors.last?.camera == "35 mm"
              && doors.last?.length == Time(seconds: 3) && doors.last?.takes.isEmpty == true && planPanel.open == doors.last?.id, "\(String(describing: doors.last))")
        if let copy = doors.last?.id, twice {
            comeForward()
            window?.makeFirstResponder(board)
            let item = (NSApp.delegate as? AppDelegate)?.menuItem(for: #selector(NSText.delete(_:)))
            let ready = item.map { (NSApp.delegate as? AppDelegate)?.enabled($0) == true } == true
            if ready, let action = item?.action { NSApp.sendAction(action, to: nil, from: item) }
            check("Edit › Delete removes the selected shot", await until { self.project?.plan.contains { $0.id == copy } == false } && ready, "\(ready)")
        }

        // Two files beside the shots: a shot each, in one step.
        let count = project?.plan.count ?? 0, step = revision, held = project
        guard let last = board.frames.last else { return }
        let drag = FakeDrag([], in: window)
        drag.board.clearContents()
        drag.board.writeObjects([file, file].map { MediaPoolPanel.writer($0) })
        drag.draggingLocation = board.convert(NSPoint(x: min(board.bounds.maxX - 6, last.maxX + 7), y: last.midY), to: nil)
        let takes = board.draggingUpdated(drag), line = board.dropLine
        let took = board.performDragOperation(drag)
        let made = await until { self.project?.plan.count == count + 2 }
        let new = project?.plan.suffix(2) ?? []
        check("files dropped beside the shots make a shot each, named after them", takes == .copy && line != nil && took && made && revision == step + 1
              && new.allSatisfy { $0.what == (file.name as NSString).deletingPathExtension && $0.takes.first?.asset == file.id }, "\(new.map(\.what)), \(revision - step) steps")
        if made { _ = try await call("history.undo", [:]) }
        check("one undo takes the dropped shots back", await until { self.project == held }, "")

        // On the day what has footage waits under the rest, and a new shot keeps the list.
        planPlace.tab = "On the day"
        let order = board.order.map { board.rows[$0].card.id }
        check("On the day a shot with footage is under Already covered", board.groups.last?.title == "Already covered"
              && (order.firstIndex(of: ids[1]) ?? 0) > (order.firstIndex(of: ids[0]) ?? 99), "\(board.groups.map(\.title))")
        planPlace.addCard()
        let stayed = await until { self.project?.plan.count == count + 1 }
        check("a shot added on the day keeps the person in the list", stayed && planPlace.tab == "On the day", planPlace.tab)
        window?.makeFirstResponder(nil)
        planPlace.tab = "Board"
        for _ in 0..<8 where project != before { _ = try await call("history.undo", [:]); _ = await until(1) { self.project == before } }
    }
}
