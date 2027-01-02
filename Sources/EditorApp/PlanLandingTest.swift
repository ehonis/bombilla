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
        let first = planStrip.rect(of: planStrip.plan.rows[0])
        func stripPoint(_ y: CGFloat) -> NSPoint {
            timeline.convert(NSPoint(x: first.minX + 2, y: y), from: planStrip)
        }
        let back = stripPoint(first.midY)
        for (name, out, end) in [("returning from above", stripPoint(-30), back),
                                 ("returning from below", stripPoint(planStrip.bounds.maxY + 30), back),
                                 ("letting go 3 pt above", stripPoint(-3), stripPoint(-3)),
                                 ("letting go 30 pt above", stripPoint(-30), stripPoint(-30))] {
            down(1, to: out)
            if out != end { planStrip.mouseDragged(with: mouse(.leftMouseDragged, end)) }
            let cleared = timeline.drop == nil && timeline.plan == nil && planStrip.drag?.placing == false
            planStrip.mouseUp(with: mouse(.leftMouseUp, end))
            let reordered = await until(1) { self.timeline.project?.plan.first?.id == start.plan.last?.id }
            check("\(name) the strip reorders the card", cleared && reordered, "")
            if reordered { _ = try await call("history.undo", [:]) }
            _ = await until { self.planStrip.plan.rows.map(\.card.id) == start.plan.map(\.id) }
        }
        for (name, point, placing) in [("above the strip", stripPoint(-3), false), ("over the timeline", to, true)] {
            down(1, to: point)
            let held = planStrip.drag?.placing == placing && (timeline.drop != nil) == placing
            press(53, "\u{1b}", [])
            let cancelled = await until { self.planStrip.drag == nil && self.timeline.drop == nil && self.timeline.plan == nil }
            planStrip.mouseUp(with: mouse(.leftMouseUp, point))
            let after = await currentProject()
            check("Escape \(name) cancels the card drag", held && cancelled && after?.plan == start.plan && after?.tracks == start.tracks, "")
        }
        let empty = start.plan[0].id
        guard await perform([AttachToCard(card: empty, media: take.asset, from: take.from, to: take.to)], in: openSession) else {
            return check("two cards with the same take", false, "")
        }
        let both = project, before = revision
        down(1, to: to)
        let preview = timeline.plan
        check("a single take needs no number", preview?.note.contains("Take ") == false, preview?.note ?? "")
        let placed = preview?.project.tracks.first(where: { $0.id == main.id })?.clips.first { $0.id == preview?.lead }
        check("dragging a card down previews its marked take", placed?.asset == take.asset && placed?.sourceStart == take.from && placed?.sourceDuration == take.to - take.from, "\(to) in \(timeline.visibleRect), \(preview?.note ?? "no preview")")
        planStrip.mouseUp(with: mouse(.leftMouseUp, to))
        let landed = await until { self.timeline.plan == nil && self.timeline.project?.tracks == preview?.project.tracks }
        check("the take lands without a reorder", landed && placed != nil && timeline.project?.plan == both?.plan, "")
        let credited = placed.flatMap { project?.cardsByClip()[$0.id] }
        check("overlapping takes credit only the dragged card in preview and in the cut",
              landed && placed?.card == start.plan[1].id && credited == start.plan[1].id && revision == before + 1,
              "card \(String(describing: placed?.card)), credited \(String(describing: credited)), expected \(start.plan[1].id)")
        if project != both { _ = try await call("history.undo", [:]) }
        check("one undo removes just the dropped take", await until { self.project == both }, "")
        if await currentProject() != start { _ = try await call("history.undo", [:]) }
        _ = await until { self.timeline.project == start }
        if var absent = try? start.asset(take.asset), let still = start.media.first(where: { $0.kind == .image }) {
            absent.id = .random("media")
            absent.path += ".gone"
            absent.fingerprint += "-absent"
            for file in [absent, still, try start.asset(take.asset)] {
                let short = file.id == take.asset
                let add = AttachToCard(card: empty, media: file.id, to: short ? Time(ticks: 1) : nil)
                let setup: [any EditorCommand] = file.id == absent.id ? [AddMedia(assets: [absent]), add] : [add]
                guard await perform(setup, in: openSession) else { return check("a take to preview", false, file.name) }
                _ = await until { self.mediaPanel.places[file.id] != nil }
                down(0, to: to)
                if file.isImage {
                    let length = timeline.drop?.items.first?.length(in: start)
                    check("dragging a whole still uses its library length", length == start.usualLength(of: file), "\(String(describing: length?.seconds))")
                } else {
                    let why = short ? "Mark at least one frame" : "Locate it"
                    check("dragging a take asks to \(short ? "mark at least one frame" : "locate the file")", timeline.drop == nil && message?.0.contains(why) == true, timeline.plan?.label ?? message?.0 ?? "")
                }
                planStrip.cancelCard()
                _ = try await call("history.undo", [:])
                _ = await until { self.timeline.project == start }
            }
        } else { check("a still and a movie to drag", false, "") }
        let card = start.plan[1]
        _ = try await call("plan.attach", ["card": .string(card.id.raw), "media": .string(take.asset.raw), "from": .number(0), "to": .number(1)])
        _ = await until { self.planStrip.plan.rows.last?.card.takes.count == 2 }
        down(1, to: to)
        check("the card names the accepted take being placed", timeline.plan?.note.contains("Take 1 of 2") == true, timeline.plan?.note ?? "")
        press(48, "\t", [])
        let other = await until(1) { self.timeline.plan?.note.contains("Take 2 of 2") == true }
        let range = timeline.drop?.items.first?.range
        check("Tab takes its next one, in the same place", other && range == TimeRange(start: .zero, end: Time(seconds: 1)) && timeline.plan?.commands.isEmpty == false, timeline.plan?.note ?? "")
        planStrip.cancelCard()
        _ = try await call("history.undo", [:])
        _ = await until { self.timeline.project?.plan == start.plan }
        let away = NSPoint(x: timeline.visibleRect.maxX - 12, y: destination.y)
        down(0, to: away)
        planStrip.mouseUp(with: mouse(.leftMouseUp, away))
        check("an empty card asks for footage and leaves the plan alone", message?.0 == "Attach footage first" && timeline.drop == nil && timeline.project?.plan == start.plan, message?.0 ?? "")
        // Nothing of it is in the film to go to: the card itself.
        let box = planStrip.rect(of: planStrip.plan.rows[0])
        planStrip.mouseDown(with: mouse(.leftMouseDown, NSPoint(x: box.midX, y: box.midY), in: planStrip, clicks: 2))
        check("a double-click on a card without a clip opens it in Plan", await until(1) { self.here == .plan && self.planPanel.open == empty }, "\(here)")
        go(to: .edit)
    }
}
