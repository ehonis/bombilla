import AppKit
import EditorCore
import EditorKit

/// What is being typed: ⌘S over it, an agent that sets the same value, a
/// search that ends, and Reset Position beside it.
extension MainWindowController {
    private func put(_ text: String, in field: NSTextField) {
        field.window?.makeFirstResponder(field)
        guard let editor = field.currentEditor() as? NSTextView else { return }
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    func testTypedValues(_ app: AppDelegate, _ check: (String, Bool, String) -> Void) async throws {
        guard await front(window), let main = project?.tracks.first(where: { $0.kind == .main && !$0.locked })?.clips.first else { return check("a clip to type about", false, "") }
        try await testSaveKey(main, check)
        try await testResetPlace(app, main, check)
        try await testSearchEnds(app, check)
        try await testSettingsFollow(app, check)
        _ = await front(window)
    }

    private func typing(in field: NSTextField) -> String? { (window?.firstResponder as? NSTextView).flatMap { $0.delegate === field ? $0.string : nil } }

    private func testSaveKey(_ main: Clip, _ check: (String, Bool, String) -> Void) async throws {
        go(to: .edit, tab: "Effects")
        timeline.select([main.id])
        _ = try await call("player.seek", ["time": .number(main.start.seconds + 0.1)])
        _ = await until { self.lastPanelTarget == [main.id] }
        if let field = effectsPanel.allSubviews.compactMap({ $0 as? ScrubNumberField }).first(where: { $0.accessibilityLabel() == "Scale value" }) {
            put("abc", in: field)
            show("-")
            await Hands.press("cmd+s")
            await pause(0.3)
            check("⌘S over a number that cannot be read keeps it and says so", typing(in: field) == "abc" && message?.0.contains("“abc”") == true, "\(typing(in: field) ?? "not typing"), \(message?.0 ?? "")")
            put("", in: field)
            show("-")
            await Hands.press("cmd+s")
            await pause(0.3)
            check("⌘S over an empty number says what to do", typing(in: field) == "" && message?.0 == "Type a value, or press Escape to keep the old one", "\(typing(in: field) ?? "not typing"), \(message?.0 ?? "")")
            await Hands.press("escape")
        } else { check("the Scale field for ⌘S", false, "") }

        func comments() -> [Comment] { project?.comments ?? [] }
        let before = comments()
        go(to: .edit, tab: "Comments")
        func field(_ hint: String) -> AddField? { window?.contentView?.allSubviews.compactMap { $0 as? AddField }.first { $0.placeholderString == hint && !$0.isHiddenOrHasHiddenAncestor } }
        _ = await until { field("Comment at the playhead") != nil }
        guard let new = field("Comment at the playhead") else { return check("the field for a comment", false, "") }
        put("Half a tho", in: new)
        show("-")
        await Hands.press("cmd+s")
        await pause(0.3)
        check("⌘S over a comment adds nothing and says it is not added yet",
              comments() == before && typing(in: new) == "Half a tho" && message?.0 == "Your comment isn’t added yet. Return adds it", "\(comments().count - before.count) added, \(typing(in: new) ?? "not typing"), \(message?.0 ?? "")")
        await Hands.press("return")
        guard await until(2, { comments().count == before.count + 1 }), let made = comments().first(where: { c in !before.contains { $0.id == c.id } }) else { return check("Return adds the comment", false, "") }
        _ = await until { field("Reply") != nil }
        if let answer = field("Reply") {
            put("And", in: answer)
            await Hands.press("cmd+s")
            await pause(0.3)
            check("and the same for a reply", comments().first { $0.id == made.id }?.replies.isEmpty == true && typing(in: answer) == "And" && message?.0.contains("reply isn’t added") == true, message?.0 ?? "")
            put("", in: answer)
        } else { check("the field for a reply", false, "") }
        window?.makeFirstResponder(timeline)
        _ = try await call("comment.remove", ["ids": .array([.string(made.id.raw)])])
    }

    private func testResetPlace(_ app: AppDelegate, _ main: Clip, _ check: (String, Bool, String) -> Void) async throws {
        func clip() -> Clip? { project?.tracks.flatMap(\.clips).first { $0.id == main.id } }
        go(to: .edit, tab: "Effects")
        timeline.select([main.id])
        _ = await until { self.lastPanelTarget == [main.id] }
        let id = JSONValue.string(main.id.raw)
        func keys(_ p: String, _ v: Double) -> [String: JSONValue] { ["clip": id, "property": .string(p), "keyframes": .array([.object(["time": .number(main.start.seconds), "value": .number(v)])])] }
        func item() -> NSMenuItem? { self.pictureMenu()?.item(withTitle: "Reset Position") }
        let start = await revisionNow()
        _ = try await call("clip.setTransform", ["ids": .array([id]), "opacity": .number(0.7)])
        _ = try await call("clip.setKeyframes", keys("opacity", 0.3))
        _ = await until { clip()?.keyframes["opacity"] != nil }
        let off = item().map { !app.enabled($0) } ?? false
        _ = try await call("clip.setTransform", ["ids": .array([id]), "x": .number(0.7)])
        _ = try await call("clip.setKeyframes", keys("scale", 0.5))
        _ = await until { clip()?.keyframes["scale"] != nil && self.lastPanelTarget == [main.id] }
        let moved = clip()
        if let i = item(), app.enabled(i), let action = i.action { _ = NSApp.sendAction(action, to: i.target, from: i) }
        let reset = await until { clip()?.transform.x == 0.5 && clip()?.keyframes["scale"] == nil }
        let after = clip()
        check("Reset Position resets place, size and turn, leaves opacity and its keys, and is off without any of the three",
              off && reset && after?.opacity == moved?.opacity && after?.keyframes["opacity"] == moved?.keyframes["opacity"] && after?.keyframes["opacity"] != nil, "off \(off), reset \(reset), opacity \(after?.opacity ?? -1), keys \(after?.keyframes.keys.sorted() ?? [])")
        _ = try await call("history.undo", [:])
        check("and is one undo step", await until { clip() == moved }, "")
        while await revisionNow() > start, clip() != main { if (try? await call("history.undo", [:])) == nil { break }; _ = await until(0.4) { clip() == main } }

        // N2: on a locked track, with nothing chosen, the crop is off.
        guard let track = project?.tracks.first(where: { $0.clips.contains { $0.id == main.id } }) else { return }
        timeline.select([])
        _ = try await call("player.seek", ["time": .number(main.start.seconds + 0.1)])
        _ = await until { self.lastPanelTarget == [main.id] }
        func crop() -> Bool { pictureMenu()?.item(withTitle: "Crop on Picture").map { app.enabled($0) } ?? false }
        let free = crop()
        _ = try await call("track.set", ["id": .string(track.id.raw), "locked": .bool(true)])
        _ = await until { self.project?.tracks.first { $0.id == track.id }?.locked == true }
        let locked = crop()
        _ = try await call("history.undo", [:])
        _ = await until { self.project?.tracks.first { $0.id == track.id }?.locked == false }
        check("Crop on Picture is off on a locked track, also with nothing chosen", free && !locked, "free \(free), locked \(locked)")
    }

    private func testSearchEnds(_ app: AppDelegate, _ check: (String, Bool, String) -> Void) async throws {
        func who() -> String { window?.firstResponder.map { "\(Swift.type(of: $0))" } ?? "nothing" }
        let find = app.menuItem(for: #selector(find(_:)))
        go(to: .plan, tab: "Agent notes")
        let notes = planPlace.notes
        await notes.reloadNow()
        if notes.notes.isEmpty { check("Find is off in Agent Notes without a note", find.map { !app.enabled($0) } == true, "") }
        let names = ["zz-alpha", "zz-beta"]
        for name in names { _ = try await call("notes.write", ["name": .string(name), "content": .string("A note named \(name)")]) }
        await notes.reloadNow()
        if let table = notes.list as? NSTableView, let row = notes.notes.firstIndex(where: { $0["name"]?.stringValue == "zz-beta" }) {
            table.selectRowIndexes([row], byExtendingSelection: false)
            _ = await until { notes.text.string.contains("zz-beta") }
            let before = notes.text.string, on = find.map { app.enabled($0) } == true
            await Hands.press("cmd+f")
            for key in ["a", "return"] { await Hands.press(key) }
            let searched = await until { notes.text.string != before }
            await Hands.press("escape")
            let back = await until { notes.text.string == before }
            check("Escape from a search of the notes shows the note again and gives its list the keys",
                  on && searched && back && window?.firstResponder === table && table.selectedRow == row && notes.search.stringValue.isEmpty, "on \(on), searched \(searched), back \(back), \(who()), row \(table.selectedRow)")
            // The answer is still on its way when the search ends.
            await Hands.press("cmd+f")
            put("zz", in: notes.search)
            notes.search.sendAction(notes.search.action, to: notes.search.target)
            _ = leaveSearch()
            await pause(0.5)
            check("and a late answer changes nothing", notes.text.string == before && window?.firstResponder === table, "\(notes.text.string.prefix(40)), \(who())")
            // The same with an answer that surely comes last.
            let (gate, open) = AsyncStream<Void>.makeStream()
            notes.held = Task { for await _ in gate {} }
            await Hands.press("cmd+f")
            put("zz", in: notes.search)
            notes.search.sendAction(notes.search.action, to: notes.search.target)
            await pause(0.3)
            notes.held = nil
            _ = leaveSearch()
            await pause(0.3)
            open.finish()
            await pause(0.3)
            check("  also when it was kept back until the note was there again", notes.text.string == before, "\(notes.text.string.prefix(40))")
            // The picked note goes while a search is on, then the last one.
            var beeps: [String] = []
            for name in ["zz-beta", "zz-alpha"] {
                await Hands.press("cmd+f")
                for key in ["a", "return"] { await Hands.press(key) }
                _ = try await call("notes.remove", ["name": .string(name)])
                show("-")
                await Hands.press("escape")
                await pause(0.5)
                if message?.0 != "-" { beeps.append(message?.0 ?? "") }
                if notes.text.string.contains(name) || !notes.search.stringValue.isEmpty { beeps.append("still \(name)") }
            }
            let rest = notes.notes.compactMap { $0["name"]?.stringValue }
            check("Escape after the picked note is gone, and after the last one, shows what there is without an error",
                  beeps.isEmpty && !rest.contains("zz-alpha") && (rest.isEmpty ? notes.text.string.isEmpty && window?.firstResponder !== table : !notes.text.string.isEmpty), "\(beeps), left \(rest), \(who())")
        } else { check("notes to search", false, "") }
        for name in names { _ = try? await call("notes.remove", ["name": .string(name)]) }

        go(to: .edit, tab: "Words")
        let bare = project?.transcripts.isEmpty == true
        if bare {
            check("Find in Words goes to the footage when there are no words", searchInFront === mediaPanel.browser.search, "")
            guard let asset = project?.tracks.first(where: { $0.kind == .main })?.clips.first?.asset else { return }
            let json = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-words-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: json) }
            try Data(#"{"words": [{"text": "waves", "start": 0.1, "end": 0.4}, {"text": "zigzag", "start": 0.5, "end": 0.9}]}"#.utf8).write(to: json)
            _ = try await call("transcript.import", ["asset": .string(asset.raw), "path": .string(json.path)])
        }
        let filled = await until(3) { !self.wordsPanel.search.isHiddenOrHasHiddenAncestor && !self.wordsPanel.text.string.isEmpty }
        // The words never had the keyboard, and then with the cursor in front of the first one:
        // getting the keys is no click on it.
        var moved: [String] = []
        for again in [false, true] {
            if again {
                wordsPanel.text.setSelectedRange(NSRange(location: 0, length: 0))
                await pause(0.2)
            }
            _ = try await call("player.seek", ["time": .number(0.9)])
            _ = await until { abs(self.runtime.player.currentTime.seconds - 0.9) < 0.05 }
            await Hands.press("cmd+f")
            for key in ["z", "escape"] { await Hands.press(key) }
            await pause(0.4)
            let now = runtime.player.currentTime.seconds
            if abs(now - 0.9) >= 0.05 || window?.firstResponder !== wordsPanel.text { moved.append("0.9 → \(now), \(who())") }
        }
        check("Escape from a search of the words leaves the playhead where it is", filled && moved.isEmpty, moved.joined(separator: " | "))
        window?.makeFirstResponder(wordsPanel.text)
        wordsPanel.text.setSelectedRange(NSRange(location: 0, length: 3))
        await pause(0.2)
        let was = wordsPanel.text.selectedRange()
        await Hands.press("cmd+f")
        let there = (window?.firstResponder as? NSTextView)?.delegate === wordsPanel.search
        for key in ["z", "escape"] { await Hands.press(key) }
        await pause(0.3)
        check("Escape from a search of the words goes back to the words, with what was selected",
              filled && there && window?.firstResponder === wordsPanel.text && was.length == 3 && wordsPanel.text.selectedRange() == was && wordsPanel.search.stringValue.isEmpty, "words \(filled), there \(there), \(who()), \(was) → \(wordsPanel.text.selectedRange())")
        if bare { _ = try await call("history.undo", [:]) }
    }

    private func testSettingsFollow(_ app: AppDelegate, _ check: (String, Bool, String) -> Void) async throws {
        let store = runtime.editor.settings, kept = store.current
        app.showSettings(keys: false)
        guard let s = app.settingsWindow, let w = s.window, await front(w) else { return check("Settings that follow", false, "") }
        defer {
            try? store.update { $0 = kept }
            s.filter.stringValue = ""
            s.applyFilter()
            w.close()
        }
        s.filter.stringValue = ""
        s.applyFilter()
        func row(_ path: String) -> SettingRow? { s.list.rows.first { $0.path == path } }
        func text(_ f: NSTextField) -> String { f.currentEditor()?.string ?? f.stringValue }
        func set(_ key: String, _ v: JSONValue) async throws { _ = try await call("settings.set", ["key": .string(key), "value": v]) }

        if let pause = row("cutRules.silence.minPause"), let field = pause.control as? ScrubNumberField {
            try await set("cutRules.silence.minPause", .number(0.41))
            let open = await until { text(field) == "0.41 s" }
            put("9", in: field)
            try await set("cutRules.silence.minPause", .number(0.52))
            await self.pause(0.2)
            let typed = text(field)
            await Hands.press("escape")
            check("Settings shows what an agent set while it is open, and Escape from typing shows that too",
                  open && typed == "9" && field.stringValue == "0.52 s" && store.current.cutRules.silence.minPause == 0.52, "open \(open), while typing \(typed), then \(field.stringValue)")
            w.makeFirstResponder(field)
            try await set("cutRules.silence.minPause", .number(0.63))
            _ = await until { text(field) == "0.63 s" }
            w.makeFirstResponder(nil)
            check("leaving a number without typing writes nothing", store.current.cutRules.silence.minPause == 0.63 && field.stringValue == "0.63 s", "\(store.current.cutRules.silence.minPause), \(field.stringValue)")
        } else { check("Minimum pause in Settings", false, "") }
        if let words = s.list.rows.first(where: { $0.kind == .text }), let field = words.control as? SoftField {
            let old = words.value
            w.makeFirstResponder(field)
            try await set(words.path, .string("agent one"))
            let along = await until { text(field) == "agent one" }
            w.makeFirstResponder(nil)
            let stays = words.value == .string("agent one")
            put("mine", in: field)
            try await set(words.path, .string("agent two"))
            await pause(0.2)
            let typed = text(field)
            await Hands.press("escape")
            check("the same for a text", along && stays && typed == "mine" && field.stringValue == "agent two" && words.value == .string("agent two"), "\(words.path): along \(along), stays \(stays), typed \(typed), then \(field.stringValue)")
            try await set(words.path, old)
        } else { check("a text in Settings", false, "") }

        // N1: a search draws the rows anew.
        let loud = "cutRules.voiceLoudnessLUFS"
        row(loud)?.set(.number(12))
        let why = row(loud)?.refusal
        s.filter.stringValue = "minimum"
        s.applyFilter()
        let away = row(loud) == nil
        s.filter.stringValue = ""
        s.applyFilter()
        let again = row(loud)?.refusal
        try await set(loud, .number(-15))
        let over = await until { row(loud)?.refusal == nil }
        check("a refusal is still there after a search, and goes when the value changes", why != nil && away && again == why && over, "\(why ?? "none"), \(again ?? "none"), over \(over)")
        // N6
        let fine = s.list.rows.filter { r in
            guard case .number(let rule, _) = r.kind, rule.whole, let f = r.control as? ScrubNumberField else { return false }
            return f.fineStep != f.fineStep.rounded() || f.fineStep < 1
        }.map(\.path)
        check("whole numbers go by whole numbers, also slowly", fine.isEmpty, fine.joined(separator: ", "))
    }
}
