import AppKit
import EditorCore
import EditorKit

/// The self-test's part on the places: what stays the same from one to the
/// next, and how the window shares out its room.
extension MainWindowController {
    func testPlaces(_ check: (String, Bool, String) -> Void) async throws {
        testPostCounts(check)
        guard let first = await currentProject()?.tracks.first(where: { $0.kind == .main })?.clips.first else { return check("a clip for the places", false, "") }
        func place(_ n: PlaceName) -> (any Place)? { places.first { $0.name == n } }
        go(to: .edit)
        timeline.markedRange = nil
        timeline.select([first.id])
        let at = first.start + Time(seconds: min(0.4, first.duration.seconds / 2)).snapped(to: .fps30)
        _ = try await call("player.seek", ["time": .number(at.seconds)])
        _ = await until { self.timeline.pendingSeek == nil && self.timeline.playhead == at }
        let marked = (start: first.start, end: at)
        timeline.markedRange = marked

        // Through every place by its key, and back.
        var wrong: [String] = []
        for (i, n) in (PlaceName.allCases + [.edit]).enumerated() {
            let key = "cmd+\(PlaceName.allCases.firstIndex(of: n)! + 1)"
            if !handleKey(key) { wrong.append("\(key) does nothing") }
            _ = await until { self.here == n }
            try? await Task.sleep(nanoseconds: 60_000_000)
            if here != n || rail.selected != n || place(n)?.view.window !== window || host.subviews.count != 1 { wrong.append("\(i): \(n) is not shown") }
            if timeline.playhead != at || runtime.player.currentTime != at { wrong.append("\(n): playhead \(timeline.playhead.seconds)") }
            if timeline.selection != [first.id] || timeline.markedRange?.start != marked.start || timeline.markedRange?.end != marked.end { wrong.append("\(n): selection \(timeline.selection)") }
        }
        check("⌘1 to ⌘5 go through every place and back, and the playhead, the selection and the marked range stay", wrong.isEmpty, wrong.joined(separator: "; "))
        timeline.markedRange = nil

        // A lit row of History, at the popover's width: its button takes only the room of its words.
        var amiss: [String] = []
        for (title, fits) in [("Change the project name", true), ("Tighten the opening and take the long pause out before the second answer: Trim a clip (4)", false)] {
            let row = HistoryRow(.init(revision: 1, op: "apply", at: "10:00", agent: nil, what: title), isNow: false) { _ in }
            row.frame = NSRect(x: 0, y: 0, width: HistoryList.size.width - 16, height: 46)
            row.layoutSubtreeIfNeeded()
            let still = row.what.frame.origin
            for by in ["mouse", "keys"] {
                (row.hovered, row.picked) = (by == "mouse", by == "keys")
                row.layoutSubtreeIfNeeded()
                let whole = row.what.frame.width >= row.what.intrinsicContentSize.width
                if row.back.isHidden || row.back.frame.width != row.back.intrinsicContentSize.width || row.what.frame.maxX > row.back.frame.minX || whole != fits || row.what.frame.origin != still {
                    amiss.append("\(by): \(row.what.frame) beside \(row.back.frame)")
                }
            }
            (row.hovered, row.picked) = (false, false)
            row.layoutSubtreeIfNeeded()
            if !row.back.isHidden || row.what.frame.origin != still { amiss.append("the button stays") }
        }
        check("a short title in History is whole beside Go back to here, and nothing moves", amiss.isEmpty, amiss.joined(separator: "; "))

        // A real click on the rail.
        func click(_ v: NSView, _ p: NSPoint? = nil) {
            let at = v.convert(p ?? NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
            func e(_ t: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            window?.contentView?.superview?.hitTest(at)?.mouseDown(with: e(.leftMouseDown))
        }
        func item(_ n: PlaceName) -> RailItem? { rail.allSubviews.compactMap { $0 as? RailItem }.first { $0.place == n } }
        if let v = item(.color) { click(v) }
        check("a click on the rail goes to a place", here == .color, "\(here)")

        // The strip under the picture picks a clip and goes to it.
        let clips = await currentProject()?.tracks.first { $0.kind == .main }?.clips ?? []
        if let other = clips.last, other.id != first.id {
            let strip = colorPlace.strip
            window?.contentView?.layoutSubtreeIfNeeded()
            if let p = strip.middle(of: other.id.raw) {
                strip.scrollToVisible(NSRect(x: p.x - 50, y: 0, width: 100, height: 10))
                click(strip, p)
            }
            let ok = await until { self.timeline.selection == [other.id] && self.timeline.playhead == other.start && self.lastPanelTarget == [other.id] }
            check("a clip in Color's strip is picked with a click, and shown", ok, "\(timeline.selection) at \(timeline.playhead.seconds)")
            timeline.select([first.id])
        }

        // Without its look while the key is held; the project does not change.
        let before = project
        look(without: true)
        try? await Task.sleep(nanoseconds: 200_000_000)
        look(without: false)
        check("seeing the film without its look changes nothing", project == before && !isWithoutLooks, "")

        // The film plays on where it can be seen and stops where it cannot.
        _ = try await call("player.seek", ["time": .number(0)])
        _ = try await call("player.play", [:])
        var ok = await until { self.runtime.player.isPlaying }
        go(to: .edit)
        let on = runtime.player.isPlaying
        go(to: .plan)
        let off = await until { !self.runtime.player.isPlaying }
        check("playing goes on from Color to Edit and stops in Plan", ok && on && off, "\(ok) \(on) \(off)")

        // Keys that cut do nothing where there is no timeline.
        _ = try await call("player.seek", ["time": .number(at.seconds)])
        timeline.select([first.id])
        let r = await runtime.editor.session?.revision, drags = timelineSettings
        var took: [String] = []
        for p in places where p.name != .edit {
            for tab in p.tabs.isEmpty ? [""] : p.tabs {
                go(to: p.name, tab: tab.isEmpty ? nil : tab)
                for k in ["delete", "cmd+b", "q", ",", ".", "g", "n"] where handleKey(k) { took.append("\(p.name) \(tab): \(k)") }
                if p.name == .share { copy(nil) }
                cut(nil)
            }
        }
        try? await Task.sleep(nanoseconds: 200_000_000)
        let now = await runtime.editor.session?.revision
        check("Delete, ⌘B and the other keys that cut change nothing where there is no timeline", took.isEmpty && r == now && drags == timelineSettings, took.joined(separator: ", "))
        go(to: .share, tab: "Export")
        let plays = handleKey("space"), runs = await until { self.runtime.player.isPlaying }
        runtime.player.pause()
        check("Space plays the film where it is exported", plays && runs, "")

        // Something held over the timeline while the window goes elsewhere: a clip, one only taken hold of, a file.
        let film = await currentProject()?.media.first { $0.info.video != nil && !$0.isImage && $0.layer == nil }
        var held: [String] = []
        for what in ["clip", "press", "file"] {
            go(to: .edit)
            window?.contentView?.layoutSubtreeIfNeeded()
            timeline.reveal([first.id])
            let track = await currentProject()?.tracks.first { $0.kind == .main }?.id ?? first.id
            guard let d = what == "file" ? film.map({ HandDrag(self, urls: [URL(fileURLWithPath: $0.path)]) }) : HandDrag(self, clip: first.id) else { held.append("\(what): not held"); continue }
            if what != "press" { d.move(to: Time(seconds: 4), .track(track)) }
            let carried = timeline.isCarrying
            go(to: .color)
            if what != "press", !carried { held.append("\(what): not carried") }
            if timeline.isCarrying || timeline.plan != nil { held.append("\(what): still held") }
            if what != "file" { d.move(to: Time(seconds: 4), .track(track)) }
            d.letGo()
            try? await Task.sleep(nanoseconds: 200_000_000)
            if await runtime.editor.session?.revision != r { held.append("\(what): changed the film") }
        }
        check("what is held over the timeline goes back when the window goes elsewhere", held.isEmpty, held.joined(separator: "; "))

        // Return in the list of files, as a real key.
        go(to: .edit, tab: "Media")
        if let film {
            let list = mediaPanel.browser.grid
            mediaPanel.select([film.id])
            window?.makeFirstResponder(list)
            press(36, "\r", [])
            let came = await until { await self.runtime.editor.session?.revision != r }
            check("Return in the list puts a file on the timeline", came && here == .edit, "\(window?.firstResponder === list)")
            _ = handleKey("cmd+z")
            _ = await until { self.project == before }
            timeline.select([first.id])
        }

        // An undo of something made in another place says where.
        go(to: .edit)
        _ = try await call("plan.add", ["what": .string("Elsewhere"), "id": .string("card_elsewhere")])
        _ = await until { self.project?.plan.contains { $0.id == "card_elsewhere" } == true }
        await runTool("history.undo", .object([:]))
        let said = message?.0 ?? ""
        toast.button?.1()
        check("an undo of a change in another place says so and leads there", said == "Undid a change in Plan" && here == .plan, "\(said), \(here)")

        // The rail with the arrow keys.
        go(to: .plan)
        ok = rail.take("down") && here == .footage && rail.take("up") && here == .plan && !rail.take("space")
        check("the arrow keys go along the rail", ok, "\(here)")

        // Old names of panels. Plan now has tabs. Opening it by its old
        // name keeps the part the person left in front.
        var lost: [String] = []
        for (label, n, tab) in [("Media", PlaceName.edit, "Media"), ("Clip", .edit, "Clip"), ("Color", .color, "Grade"), ("Effects", .edit, "Effects"), ("Accent", .color, "Accent"), ("Words", .edit, "Words"), ("Plan", .plan, planPlace.tab)] {
            await runTool("ui.panel", .object(["panel": .string(label)]))
            if here != n || self.place.tab != tab || panelName != label { lost.append("\(label): \(here) \(self.place.tab)") }
        }
        check("panels open by the names they had", lost.isEmpty, lost.joined(separator: "; "))

        // Asked for from another place, in a window that was made smaller there.
        let large = window?.frame ?? .zero
        go(to: .edit, tab: "Clip")
        resize(width: 1300, height: 800)
        go(to: .plan)
        resize(width: 1100, height: 700)
        ok = go(to: .edit, tab: "Words") && self.place.tab == "Words" && editPlace.showsLibrary
        check("a pane is there when it is asked for in a window that got smaller", ok, "\(self.place.tab) \(editPlace.showsLibrary)")
        window?.setFrame(large, display: true)

        // Panes that hide, and stay hidden for the next launch.
        go(to: .edit)
        let was = (memory.hidesLibrary, memory.hidesInspector, editPlace.showsLibrary, editPlace.showsInspector)
        editPlace.show(inspector: true)
        editPlace.show(inspector: false)
        func settle() { window?.contentView?.layoutSubtreeIfNeeded() }
        settle()
        ok = editPlace.inspector.isHidden && !editPlace.showsInspector
        editPlace.tab = "Effects"
        settle()
        ok = ok && !editPlace.inspector.isHidden && editPlace.inspector.tab == "Effects"
        check("a pane hides, and shows again when something in it is asked for", ok, "\(editPlace.inspector.frame)")
        keepMemory()
        let kept = WindowMemory.read(runtime.editor.settings)
        check("the place, its tabs and the window's frame are kept for the next launch", kept == memory && kept.place == .edit && kept.tabs["inspector"] == "Effects" && kept.frame?.count == 4, "\(kept)")
        editPlace.show(library: was.2)
        editPlace.show(inspector: was.3)
        (memory.hidesLibrary, memory.hidesInspector) = (was.0, was.1)
        editPlace.resized()

        // Every button of the timeline's bar in the smallest window.
        let size = window?.frame ?? .zero
        for width in [900, 946, 1000] {
            resize(width: CGFloat(width), height: 760)
            for side in ["Media", "Clip"] {
                editPlace.tab = side
                settle()
                window?.recalculateKeyViewLoop()
                let panes = editPlace.columns
                let visible = stage.allSubviews.compactMap { $0 as? NSButton }.filter { !$0.isHiddenOrHasHiddenAncestor && !($0 is NSPopUpButton) }
                let beside = [panes.left, panes.right].allSatisfy { $0.isHidden || !$0.frame.intersects(panes.middle.frame) }
                let reachable = visible.allSatisfy { $0.canBecomeKeyView && $0.previousValidKeyView?.nextValidKeyView === $0 }
                check("\(side) at \(width) leaves the transport visible and reachable by Tab", window?.contentView?.bounds.width == CGFloat(width) && beside && stage.frame.width >= Stage.least
                      && visible.count >= 5 && reachable && (side == "Clip" ? editPlace.showsInspector : editPlace.showsLibrary),
                      "\(panes.middle.frame), \(visible.count) buttons, reachable \(reachable)")
            }
        }
        resize(width: Self.least.width, height: Self.least.height)
        settle()
        let bar = timelineBar.subviews.first?.subviews.filter { !$0.isHidden && $0.frame.width > 0 }.sorted { $0.frame.minX < $1.frame.minX } ?? []
        let last = bar.last.map { $0.convert($0.bounds, to: timelineBar).maxX } ?? .infinity, clash = zip(bar, bar.dropFirst()).contains { $0.frame.maxX > $1.frame.minX + 0.5 }
        let cutOff = timelineBar.landing.allSubviews.contains { $0 is NSButton && $0.frame.width + 0.5 < $0.intrinsicContentSize.width }
        check("the timeline's bar fits the smallest window", window?.frame.width == Self.least.width && !bar.isEmpty && last <= timelineBar.bounds.width && !clash && !cutOff, "\(last) of \(timelineBar.bounds.width), \(clash) \(cutOff)")
        window?.setFrame(size, display: true)

        // The room for each side, without a window.
        func plan(_ w: CGFloat, _ h: CGFloat, _ shape: CGFloat, _ l: Bool = true, _ r: Bool = true) -> Columns.Plan { Columns.plan(CGSize(width: w, height: h), shape: shape, left: l, right: r) }
        let wide = plan(1366, 440, 16 / 9), tall = plan(1366, 440, 9.0 / 16), huge = plan(2400, 900, 9.0 / 16), narrow = plan(926, 340, 16 / 9), alone = plan(1366, 440, 16 / 9, false, false)
        let sums = wide == .init(left: 280, right: 340) && tall == .init(left: 420, right: 420) && huge == .init(left: 420, right: 420)
            && narrow.left >= 240 && 926 - narrow.left - narrow.right >= Stage.least && alone == .init(left: 0, right: 0)
        check("the sides take what a tall picture leaves, and give way in a small window", sums, "\(wide) \(tall) \(huge) \(narrow) \(alone)")
        let screen = NSRect(x: 0, y: 0, width: 2560, height: 1400), start = Self.firstFrame(on: screen)
        check("the first launch takes 88% by 90% of the screen, and a frame off every screen is not used again",
              start.width == 2253 && start.height == 1260 && abs(start.midX - screen.midX) <= 1 && Self.fits(start, on: [screen]) && !Self.fits(start.offsetBy(dx: 3000, dy: 0), on: [screen]), "\(start)")

        // What the agent's mark says.
        let t = Date(), a = AgentWatch()
        var states = [a.state(nil, now: t)]
        a.note("Claude", nil, changes: false, at: t); states.append(a.state(nil, now: t))
        a.note("Claude", true, changes: true, at: t); states.append(a.state(nil, now: t))
        a.note("Claude", false, changes: true, at: t); states.append(a.state(nil, now: t + 10))
        states += [a.state("taken", now: t), a.state(nil, now: t + 400)]
        check("the agent's mark is what the agent does", states == [.none, .connected("Claude"), .working("Claude"), .connected("Claude"), .blocked("taken"), .none], "\(states)")
        go(to: .edit, tab: "Clip")
        _ = try await call("player.seek", ["time": .number(0)])
        timeline.select([])
    }
}
