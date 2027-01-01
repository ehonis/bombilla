import AppKit
import EditorCore
import EditorKit

/// The self-test's part on keys that cut or take something away: one press takes one thing
/// however long it lasts, and it is in view when it goes. Also a drag that another version ends.
extension MainWindowController {
    func testKeys(asset: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        let before = timelineSettings
        defer {
            timeline.markedRange = nil
            try? runtime.editor.settings.update { $0.timeline = before }
            dragSettingsChanged()
        }
        try runtime.editor.settings.update { $0.timeline = .init() }
        go(to: .edit)
        guard let (main, over, a, b, c, o, start) = try await stage(asset) else { return check("a timeline to work on", false, "") }
        func s(_ x: Double) -> Time { Time(seconds: x) }
        func steps() async -> Int { await runtime.editor.session?.revision ?? 0 }
        func pause(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
        func has(_ id: EntityID) async -> Bool { clip(await currentProject(), id) != nil }
        func back(to p: Project? = nil) async {
            let tracks = (p ?? start).tracks
            for _ in 0..<20 {
                if await currentProject()?.tracks == tracks { break }
                _ = try? await call("history.undo", [:])
            }
            _ = await until { self.timeline.project?.tracks == tracks }
        }
        func seek(_ t: Double) async throws {
            _ = try await call("player.seek", ["time": .number(t)])
            _ = await until { self.runtime.player.currentTime == s(t) && self.timeline.playhead == s(t) }
        }
        /// Down, and held for a while: some repeats before the edit is in, some after it.
        func hold(_ code: UInt16, _ text: String, _ keys: NSEvent.ModifierFlags = []) async {
            press(code, text, keys)
            for _ in 0..<12 {
                press(code, text, keys, again: true)
                await pause(40)
            }
        }
        /// The times and the tracks in view.
        func seen(_ t: Double, _ track: EntityID) -> Bool {
            guard let p = timeline.point(at: s(t), track: track) else { return false }
            let v = timeline.visibleRect
            return p.x > v.minX + timeline.header && p.x < v.maxX && p.y > v.minY && p.y < v.maxY
        }
        func look(_ x: CGFloat, _ y: CGFloat) { timeline.scrollView?.contentView.scroll(to: NSPoint(x: x, y: y)) }

        // Held: the clip goes, and the marked range in view stays.
        _ = try await call("keymap.set", ["key": .string("ctrl+k"), "tool": .string("clip.remove"), "args": .object(["ids": .string("$selection")])])
        for (name, code, text, keys) in [("Delete", 51, "\u{7f}", []), ("forward delete", 117, "\u{f728}", []), ("another key for it", 40, "k", .control)] as [(String, UInt16, String, NSEvent.ModifierFlags)] {
            timeline.zoomToFit()
            timeline.select([c])
            timeline.markedRange = (s(1), s(2))
            var r = await steps()
            await hold(code, text, keys)
            var n = await steps() - r
            let gone = await !has(c)
            check("\(name) held takes the clip and leaves the marked range", gone && n == 1 && timeline.markedRange != nil, "gone \(gone), \(n) steps")
            r = await steps()
            press(code, text, keys)
            let cut = await until { await self.currentProject()?.duration == s(7) }
            n = await steps() - r
            check("  pressed again it takes the range", cut && n == 1 && timeline.markedRange == nil, "\(n) steps")
            await back()
        }
        _ = try await call("keymap.set", ["key": .string("ctrl+k")])

        // In a text field it goes on.
        timeline.select([c])
        timeline.markedRange = (s(1), s(2))
        let field = NSTextField(string: "Bombilla")
        field.frame = NSRect(x: 200, y: 200, width: 120, height: 24)
        window?.contentView?.addSubview(field)
        field.selectText(nil)
        (window?.firstResponder as? NSTextView)?.setSelectedRange(NSRange(location: 8, length: 0))
        var r = await steps()
        press(51, "\u{7f}", [])
        for _ in 0..<3 { press(51, "\u{7f}", [], again: true) }
        let typed = await until(1) { field.currentEditor()?.string == "Bomb" }
        var n = await steps() - r
        check("Delete held in a text field takes letters, and no clip", typed && n == 0, "\(field.currentEditor()?.string ?? "no editor"), \(n) steps")
        window?.makeFirstResponder(nil)
        field.removeFromSuperview()

        // Other keys that would go on with the next thing.
        timeline.select([c])
        await hold(53, "\u{1b}")
        check("Escape held lets go of the selection and leaves the marks", timeline.selection.isEmpty && timeline.markedRange != nil, "")
        press(53, "\u{1b}", [])
        check("  pressed again it takes the marks", await until(1) { self.timeline.markedRange == nil }, "")
        for (name, code, text, long) in [("Q", 12, "q", 11.0), ("W", 13, "w", 9.0)] as [(String, UInt16, String, Double)] {
            try await seek(5)
            r = await steps()
            await hold(code, text)
            n = await steps() - r
            let d = await currentProject()?.duration.seconds ?? 0
            check("\(name) held cuts once, and not clip after clip", n == 1 && d == long, "\(n) steps, \(d) s")
            await back()
        }
        // Two tall tracks over Main, which is under what is in view.
        _ = try await call("track.add", ["kind": .string("overlay"), "name": .string("High")])
        _ = await until { self.timeline.rows.count == 3 }
        guard let tall = await currentProject(), let high = tall.tracks.last?.id else { return check("a track over the others", false, "") }
        try runtime.editor.settings.update { $0.timeline.heights = [main.raw: 180, over.raw: 240, high.raw: 240] }
        dragSettingsChanged()
        _ = await until { self.timeline.rows.first?.height == 240 }
        timeline.zoomToFit()
        func hide() -> Bool {
            look(0, 0)
            return timeline.rows.first { $0.track.id == main }.map { $0.y >= timeline.visibleRect.maxY } == true
        }
        timeline.select([b])
        var hidden = hide()
        press(51, "\u{7f}", [])
        _ = await until { await !has(b) }
        check("Delete goes down to the track it takes a clip from", hidden && seen(6, main), "hidden \(hidden), \(timeline.visibleRect)")
        await back(to: tall)
        for (name, code, text, keys) in [("⌘B", 11, "b", .command), ("Q", 12, "q", []), ("W", 13, "w", [])] as [(String, UInt16, String, NSEvent.ModifierFlags)] {
            timeline.select([])
            try await seek(5)
            hidden = hide()
            r = await steps()
            press(code, text, keys)
            let did = await until { await steps() > r }
            check("\(name) goes down to the track it cuts", hidden && did && seen(5, main), "hidden \(hidden), cut \(did), \(timeline.visibleRect)")
            await back(to: tall)
        }

        // Both would fit, with the end of the one and the start of the other in view.
        let wide = timeline.visibleRect.width - timeline.header, deep = timeline.visibleRect.height
        func rows(_ heights: [String: Double]) async throws {
            try runtime.editor.settings.update { $0.timeline.heights = heights }
            dragSettingsChanged()
            _ = await until { self.timeline.rows.allSatisfy { Double($0.height) == heights[$0.track.id.raw] } }
        }
        func put(_ track: EntityID, _ at: Double, _ length: Double) async throws -> EntityID {
            let r = try await call("clip.add", ["asset": .string(asset.raw), "track": .string(track.raw), "start": .number(at), "sourceStart": .number(5), "sourceDuration": .number(length)])
            return EntityID(r["applied"]?.arrayValue?.first?["args"]?["id"]?.stringValue ?? "")
        }
        let above = try await put(high, 4, 4)
        _ = await until { self.timeline.rows.first?.track.clips.first?.id == above }
        try await rows([main.raw: 240, over.raw: min(240, max(40, (deep / 2).rounded())), high.raw: 240])
        timeline.select([above, b])
        hidden = hide() && timeline.selection.count == 2
        show("-")
        press(51, "\u{7f}", [])
        _ = await until { await !has(b) }
        await pause(100)
        let v = timeline.visibleRect
        let tracks = timeline.rows.filter { [high, main].contains($0.track.id) }.map { min($0.y + $0.height, v.maxY) - max($0.y, v.minY) }
        check("Delete shows both of two clips on tall tracks when they fit", hidden && tracks.count == 2 && tracks.allSatisfy { $0 >= 24 } && message?.0 == "-", "hidden \(hidden), \(tracks) points of them in \(v), \(message?.0 ?? "")")
        await back(to: tall)

        // Three far apart on the top track, two side by side on the lowest, and never both tracks.
        let top = EntityID(try await call("track.add", ["kind": .string("overlay"), "name": .string("Top")])["applied"]?.arrayValue?.first?["args"]?["id"]?.stringValue ?? "")
        var five = [b, c]
        for at in [0, 5.5, 11] { five.append(try await put(top, at, 1)) }
        _ = await until { self.timeline.rows.count == 4 && self.timeline.rows[0].track.clips.count == 3 }
        try await rows([main.raw: 240, over.raw: 240, high.raw: 240, top.raw: 240])
        timeline.pixelsPerSecond = wide / 4.4
        timeline.select(five)
        hidden = hide() && timeline.selection.count == 5
        show("-")
        press(51, "\u{7f}", [])
        let two = await until { self.message?.0 == "Removed 5 clips, 3 of them out of view" }
        check("Delete goes to the track where the most are seen at once, not to the one with the most", hidden && two && seen(7.9, main) && seen(8.1, main), "hidden \(hidden), \(timeline.visibleRect), \(message?.0 ?? "")")
        await back()
        try runtime.editor.settings.update { $0.timeline.heights = [:] }
        dragSettingsChanged()
        _ = await until { self.timeline.rows.first?.height != 240 }

        // One in view and the other not, and both fit.
        timeline.pixelsPerSecond = 100
        let room = (timeline.visibleRect.width - timeline.header)
        timeline.pixelsPerSecond = room / 7.9
        timeline.select([o, c])
        look(0, 0)
        hidden = timeline.visibleTimes.end < s(8)
        show("-")
        press(51, "\u{7f}", [])
        _ = await until { await !has(c) }
        await pause(100)
        check("Delete shows also the one of two clips that was out of view", hidden && seen(8.5, main) && seen(4.5, over) && message?.0 == "-", "hidden \(hidden), \(timeline.visibleTimes.start.seconds) to \(timeline.visibleTimes.end.seconds), \(message?.0 ?? "")")
        await back()

        // The first and the last, and both fit only from the middle.
        timeline.pixelsPerSecond = room / 6
        timeline.select([a, c])
        look(0, 0)
        hidden = timeline.visibleTimes.end < s(8)
        show("-")
        press(51, "\u{7f}", [])
        _ = await until { await !has(c) }
        await pause(100)
        check("Delete shows the first and the last clip when both fit from between", hidden && seen(3.95, main) && seen(8.05, main) && message?.0 == "-", "hidden \(hidden), \(timeline.visibleTimes.start.seconds) to \(timeline.visibleTimes.end.seconds), \(message?.0 ?? "")")
        await back()

        // Not all of them fit: they all go, and it says how many went unseen.
        timeline.pixelsPerSecond = room / 3
        look(0, 0)
        timeline.select([a, c])
        r = await steps()
        show("-")
        press(51, "\u{7f}", [])
        var said = await until { self.message?.0 == "Removed 2 clips, 1 of them out of view" }
        n = await steps() - r
        var left = await currentProject()?.tracks.flatMap(\.clips).map(\.id) ?? []
        check("Delete takes the first and the last clip, and says one was out of view", said && n == 1 && Set(left) == [b, o], "\(message?.0 ?? ""), \(n) steps, \(left.count) left")
        await back()
        timeline.pixelsPerSecond = room / 3
        look(8 * room / 3, 0)
        r = await steps()
        show("-")
        _ = await front(window)
        press(0, "a", .command)
        _ = await until { self.timeline.selection.count == 4 }
        press(51, "\u{7f}", [])
        said = await until { self.message?.0 == "Removed 4 clips, 1 of them out of view" }
        n = await steps() - r
        left = await currentProject()?.tracks.flatMap(\.clips).map(\.id) ?? []
        check("⌘A and Delete take everything, from where most of it is seen", said && n == 1 && left.isEmpty, "\(message?.0 ?? ""), \(n) steps, \(left.count) left")
        await back()
        timeline.zoomToFit()
        timeline.select([])

        // Another version opens with a clip in the hand: letting go changes neither.
        let y = timeline.point(at: .zero, track: main)?.y ?? 0
        let ways: [(name: String, keys: NSEvent.ModifierFlags, at: NSPoint)] = [
            ("slip", [.command, .option], timeline.point(at: s(6), track: main) ?? .zero),
            ("slide", [.command, .shift, .control], timeline.point(at: s(6), track: main) ?? .zero),
            ("roll", [.command, .control], NSPoint(x: timeline.xPosition(s(4)) - 3, y: y)),
        ]
        for w in ways {
            let d = HandDrag(self, at: w.at, w.keys)
            d.go(by: 14, 0, w.keys)
            let shown = await until { self.playerView.pair.says != nil }
            _ = try await call("version.add", ["name": .string("In the hand: \(w.name)")])
            _ = await until { self.project?.versions.contains { $0.name.hasSuffix(w.name) } == true && self.project?.version == self.timeline.project?.version }
            r = await steps()
            let ended = timeline.drag == nil && playerView.pair.says == nil
            d.letGo()
            await pause(300)
            n = await steps() - r
            let same = await currentProject()?.tracks == start.tracks
            check("another version ends a \(w.name), and letting go changes nothing in it", shown && ended && n == 0 && same, "shown \(shown), ended \(ended), \(n) steps, same \(same)")
        }
        try await testPlanKeys(asset: asset, check)
    }

    /// The plan has its own I, O and Delete: what has the keyboard there gets them, and not the timeline.
    private func testPlanKeys(asset: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        func steps() async -> Int { await runtime.editor.session?.revision ?? 0 }
        let cards: [EntityID] = ["keys_a", "keys_b", "keys_c"], session = await runtime.editor.session
        await perform(cards.map { AddCard(what: $0.raw, id: $0) }, in: session)
        await perform([AttachToCard(card: cards[0], media: asset, from: Time(seconds: 3), to: Time(seconds: 6))], in: session)
        go(to: .plan, tab: "Board")
        planPanel.show(card: cards[0])
        window?.contentView?.layoutSubtreeIfNeeded()
        let marked = (start: Time(seconds: 1), end: Time(seconds: 2))
        timeline.markedRange = marked
        timeline.select(timeline.project?.tracks.first?.clips.prefix(1).map(\.id) ?? [])
        let picked = timeline.selection, film = await currentProject()?.tracks
        func untouched() async -> Bool {
            let same = await currentProject()?.tracks.map(\.clips) == film?.map(\.clips)
            return same && timeline.selection == picked && timeline.markedRange?.start == marked.start && timeline.markedRange?.end == marked.end
        }

        if let strip = planPanel.content.arrangedSubviews.compactMap({ $0 as? PlanTake }).first {
            func mouse(_ type: NSEvent.EventType, _ seconds: Double) -> NSEvent {
                let at = strip.convert(NSPoint(x: strip.bounds.width * seconds / strip.asset.info.duration.seconds, y: 20), to: nil)
                return NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            func take() -> PlanCard.Take? { project?.plan.first { $0.id == cards[0] }?.takes.first }
            strip.mouseDown(with: mouse(.leftMouseDown, 4))
            strip.mouseUp(with: mouse(.leftMouseUp, 4))
            press(34, "i", [])
            let start = await until { abs((take()?.from.seconds ?? 0) - 4) < 0.1 }
            strip.mouseMoved(with: mouse(.mouseMoved, 5))
            press(31, "o", [])
            let end = await until { abs((take()?.to.seconds ?? 0) - 5) < 0.1 }
            let same = await untouched()
            check("I and O mark the take that has the keyboard, and leave the timeline's marks", start && end && same, "in \(start), out \(end), the timeline the same \(same)")
        } else { check("a take to mark with the keyboard", false, "") }

        let board = planPlace.board
        func left() -> [EntityID] { cards.filter { id in project?.plan.contains { $0.id == id } == true } }
        planPanel.show(card: cards[1])
        window?.makeFirstResponder(board)
        let r = await steps()
        press(51, "\u{7f}", [])
        for _ in 0..<12 {
            press(51, "\u{7f}", [], again: true)
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        let n = await steps() - r
        var same = await untouched()
        check("Delete held on the board removes one card, and no clip", n == 1 && left() == [cards[0], cards[2]] && same, "\(n) steps, \(left()) left, the timeline the same \(same)")
        press(51, "\u{7f}", [])
        let next = await until { left() == [cards[0]] }
        same = await untouched()
        check("  pressed again it removes the next", next && same, "\(left()) left, the timeline the same \(same)")
        await perform([RemoveCards(ids: left())], in: session)
        timeline.markedRange = nil
        timeline.select([])
        go(to: .edit)
    }
}
