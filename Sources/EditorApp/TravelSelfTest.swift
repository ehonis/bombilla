import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// Color and the inspector: a grade that travels and has a way out, the
/// original on a press, an accent that reaches the film, and answers where the
/// person pressed. Every edit is undone again.
extension MainWindowController {
    func testTravel(_ check: (String, Bool, String) -> Void) async throws {
        guard let start = await currentProject(), let main = start.tracks.first(where: { $0.kind == .main }), main.clips.count > 1, let session = openSession else {
            return check("Two clips for the grade checks", false, "")
        }
        let ids = main.clips.prefix(3).map(\.id)
        // Both clips without a grade, whatever earlier checks left on them.
        let plain: [any EditorCommand] = [AssignLook(look: nil, tracks: [main.id]), AssignLook(look: nil, clips: main.clips.map(\.id))]
        try await travelling(in: session) {
            await perform(plain, in: session)
            await pick([ids[0]])
            try await testUngraded(ids, check)
            try await testSharedGrade(ids, session, check)
            try await testGradeClipboard(ids, session, check)
            try await testColorControls(ids, session, check)
            try await testLevels(check)
        }
        let still = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-still-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: still) }
        try await travelling(in: session) { try await testAnswers(ids, start, still, session, check) }
        try await travelling(in: session) {
            try await testEffectMenu(ids, check)
            try await testTypedKeyframe(ids, session, check)
            try await testTrembling(ids, session, check)
        }
        try await travelling(in: session) { try await testAccentInFilm(session, check) }
        try await testTravelSafely(ids, plain, session, check)
        check("The checks leave the film as it was", project?.sameFilm(as: start) == true, "")
        timeline.select([])
    }

    /// Runs checks that change the film, and leaves it and the window as they
    /// were, also when one of them throws or another project is opened in the
    /// middle: then nothing more goes to that one, and this one is put back.
    func travelling(in session: EditorSession, _ body: () async throws -> Void) async throws {
        let from = await session.revision, was = (here, place.tab, timeline.playhead, runtime.player.isPlaying), picked = timeline.selection
        let folds = FoldingSection.settings?.current.openSections
        let sections = inspector.allSubviews.compactMap { $0 as? FoldingSection }.map { ($0, $0.isOpen) }
        Self.travels = session
        func back() async throws {
            Self.travels = nil
            if let (p, v) = Self.pressed { Self.pressed = nil; hand(.leftMouseUp, p, in: v) }
            for (s, open) in sections where s.isOpen != open { s.isOpen = open }
            if let folds { try? FoldingSection.settings?.update { $0.openSections = folds } }
            let here = await runtime.editor.session === session
            #if DEBUG
            // Closed by now: only the session itself still knows its steps.
            // Opened again meanwhile, it is given up for a moment.
            let again = !here && openSession?.url.standardizedFileURL == session.url.standardizedFileURL
            if again { _ = try await call("project.close", [:]) }
            if !here { try await session.reopen() }
            #else
            // Only a debug build takes a closed film up again. The one open now is not ours.
            guard here else { throw EditorError(.conflict, "The film was closed in the middle of the checks and was not put back") }
            #endif
            let me = EditContext.current.author
            while let top = await session.undoRevision, top > from, let step = await session.undoStep {
                // Someone else's step on top of ours stays, and what is under it with it.
                guard step.by == .person || (me.kind == .agent && step.agent == me.name) else { break }
                _ = try await EditContext.recording { try await session.undo() }
            }
            let now = await session.project
            #if DEBUG
            guard here else {
                try await session.close()
                if again { _ = try await call("project.open", ["path": .string(session.url.path)]) }
                return
            }
            #endif
            _ = await until { self.project == now }
            timeline.select(Array(picked))
            go(to: was.0, tab: was.1.isEmpty ? nil : was.1)
            _ = try await call("player.seek", ["time": .number(was.2.seconds)])
            if was.3 { runtime.player.play() } else { runtime.player.pause() }
        }
        do { try await body() } catch {
            do { try await back() } catch let stuck { throw EditorError(.conflict, "\(error). The film could not be put back: \(stuck)") }
            throw error
        }
        try await back()
    }

    /// The project the checks work on, while they do.
    private static var travels: EditorSession?

    private func still() throws {
        guard let s = Self.travels, openSession === s else { throw EditorError(.conflict, "Another project was opened, so the checks stopped") }
    }

    /// `call`, `Hands.press` and `hand`, but never in another project.
    func own(_ tool: String, _ args: [String: JSONValue]) async throws -> JSONValue {
        try still()
        guard await runtime.editor.session === Self.travels else { throw EditorError(.conflict, "Another project was opened, so the checks stopped") }
        return try await call(tool, args)
    }

    func press(_ key: String) async throws {
        try still()
        await Hands.press(key)
    }

    func touch(_ type: NSEvent.EventType, _ p: NSPoint, in v: NSView, _ flags: NSEvent.ModifierFlags = []) throws {
        // A release always arrives, or what is held stays held in the next project.
        if type != .leftMouseUp { try still() }
        if type == .leftMouseDown { Self.pressed = (p, v) } else if type == .leftMouseUp { Self.pressed = nil }
        hand(type, p, in: v, flags)
    }

    /// Where the mouse is down, while it is.
    private static var pressed: (NSPoint, NSView)?

    // MARK: the grade

    func panelButton(_ title: String) -> NSButton? { inspector.allSubviews.compactMap { $0 as? NSButton }.first { $0.title == title && !($0 is NSPopUpButton) } }

    func look(of id: EntityID) -> Look? { project?.wornLook(id) }

    func pick(_ ids: [EntityID]) async {
        timeline.select(ids)
        _ = await until { Set(self.lastPanelTarget) == Set(ids) }
        window?.contentView?.layoutSubtreeIfNeeded()
    }

    private func testUngraded(_ ids: [EntityID], _ check: (String, Bool, String) -> Void) async throws {
        go(to: .color, tab: "Grade")
        await pick([ids[0]])
        _ = await until { self.inspector.shownLook == nil }
        let on = inspector.allSubviews.compactMap { $0 as? Toggle }.first { $0.accessibilityLabel() == "Enable color look" }
        check("Without a grade the switch is off and dim and says why", on?.state == .off && on?.isEnabled == false && on?.toolTip == InspectorView.noGrade, on?.toolTip ?? "none")
        check("Without a grade there is nothing to save and nothing to compare", panelButton("Save…")?.isEnabled == false && !inspector.hold.isEnabled, "")
    }

    private func testSharedGrade(_ ids: [EntityID], _ session: EditorSession, _ check: (String, Bool, String) -> Void) async throws {
        let id: EntityID = "look_travel"
        var look = Look(id: id, name: "Travel")
        look.exposure = 20
        look.picked = [PickedColor(id: "color_travel", color: "#33AA66")]
        await perform([PutLook(look: look), AssignLook(look: id, clips: ids)], in: session)
        let menu = inspector.sharing, title = "Changes affect \(ids.count) clips"
        let shown = await until { !menu.isHiddenOrHasHiddenAncestor && menu.itemTitles == [title, "Change Only This Clip", "Show in Source"] }
        check("A shared grade says how many clips change, with two ways on", shown, menu.itemTitles.joined(separator: ", "))
        menu.layoutSubtreeIfNeeded()
        let room = menu.bounds.width, needs = menu.intrinsicContentSize.width
        check("The words of the sharing menu are not cut off", room >= needs - 0.5, "\(room) of \(needs), \(menu.words)")

        // The film without its grade for as long as the button is down.
        let before = await steps(), hold = inspector.hold, p = NSPoint(x: hold.bounds.midX, y: hold.bounds.midY)
        func table() -> LookUniforms? { runtime.player.built?.live.current(id) }
        _ = await until { table() == LookUniforms(look) }
        var plain = look
        plain.enabled = false
        try touch(.leftMouseDown, p, in: hold)
        let gone = await until { table() == LookUniforms(plain) }, lit = hold.contentTintColor == Theme.you
        try touch(.leftMouseUp, p, in: hold)
        let again = await until { table() == LookUniforms(look) && !self.isWithoutLooks }, n = await steps() - before
        check("Holding the button shows the original and letting go the grade, with no edit", gone && lit && again && hold.contentTintColor == nil && n == 0,
              "original \(gone), lit \(lit), grade again \(again), \(n) steps")
        check("The button names its key", hold.toolTip == "Hold to see the original (\\)", hold.toolTip ?? "")

        menu.menu?.performActionForItem(at: 1)
        let apart = await until { self.look(of: ids[0])?.id != id && self.look(of: ids[1])?.id == id }
        let copy = self.look(of: ids[0]), made = await steps() - before
        check("Change Only This Clip gives it a copy of the whole look in one step", apart && made == 1 && copy?.exposure == 20 && copy?.name == "Travel" && copy?.picked.first?.color == "#33AA66"
              && copy?.picked.first?.id != "color_travel", "\(made) steps, \(copy?.id.raw ?? "none")")
        _ = try await own("look.update", ["id": .string(copy?.id.raw ?? ""), "exposure": .number(-40)])
        let free = await until { self.look(of: ids[0])?.exposure == -40 }
        check("The others keep their grade when that clip changes", free && self.look(of: ids[1])?.exposure == 20, "")
        for _ in 0..<2 { _ = try await own("history.undo", [:]) }
        _ = await until { self.look(of: ids[0])?.id == id }
    }

    private func testGradeClipboard(_ ids: [EntityID], _ session: EditorSession, _ check: (String, Bool, String) -> Void) async throws {
        await perform([AssignLook(look: nil, clips: Array(ids.dropFirst()))], in: session)
        _ = await until { self.look(of: ids[1]) == nil }
        let strip = colorPlace.strip
        func click(_ id: EntityID, _ keys: NSEvent.ModifierFlags = []) throws {
            guard let p = strip.middle(of: id.raw) else { return }
            strip.scrollToVisible(NSRect(x: p.x - 60, y: 0, width: 120, height: 10))
            try touch(.leftMouseDown, p, in: strip, keys)
            try touch(.leftMouseUp, p, in: strip, keys)
        }
        try click(ids[0])
        let at = await until { self.timeline.selection == [ids[0]] } ? timeline.playhead : .zero
        try click(ids[1], .command)
        let two = timeline.selection == [ids[0], ids[1]]
        try click(ids[1], .command)
        check("⌘-click in the strip adds a clip and takes it out again", two && timeline.selection == [ids[0]], "\(timeline.selection.count) picked")
        try click(ids[ids.count - 1], .shift)
        await pause(0.2)
        check("⇧-click in the strip takes all up to there, and the frame stays", timeline.selection == Set(ids) && timeline.playhead == at, "\(timeline.selection.count) picked")

        // Copied with its key, pasted from the strip's own menu.
        try click(ids[0])
        _ = await until { self.lastPanelTarget == [ids[0]] }
        try await press("alt+cmd+c")
        let copied = await until { self.copiedGrade?.look?.id == "look_travel" }
        check("⌥⌘C copies the grade of the clip", copied, toast.text)
        let before = await steps()
        try click(ids[1])
        try click(ids[ids.count - 1], .shift)
        func menu(_ id: EntityID) -> NSMenu? {
            guard let p = strip.middle(of: id.raw) else { return nil }
            return strip.menu(for: mouse(.rightMouseDown, p, in: strip))
        }
        let m = menu(ids[1]), rest = ids.dropFirst()
        m?.performActionForItem(at: 1)
        let pasted = await until { rest.allSatisfy { self.look(of: $0)?.id == "look_travel" } }, n = await steps() - before
        check("Paste Grade in the strip's menu puts it on every clip picked, in one step", m?.items.map(\.title) == ["Copy Grade", "Paste Grade"] && pasted && n == 1, "\(n) steps")
        _ = try await own("history.undo", [:])
        _ = await until { self.look(of: ids[1]) == nil }

        // And the other way: a clip without a grade gives the original back.
        try click(ids[1])
        _ = await until { self.lastPanelTarget == [ids[1]] }
        menu(ids[1])?.performActionForItem(at: 0)
        try click(ids[0])
        _ = await until { self.lastPanelTarget == [ids[0]] }
        try await press("alt+cmd+v")
        let original = await until { self.look(of: ids[0]) == nil }
        check("A clip without a grade copies as the original, and ⌥⌘V pastes it", copiedGrade != nil && copiedGrade?.look == nil && original, toast.text)
        _ = try await own("history.undo", [:])
        _ = await until { self.look(of: ids[0]) != nil }

        go(to: .edit, tab: "Clip")
        timeline.select([ids[0]])
        timeline.layoutSubtreeIfNeeded()
        let clip = clip(project, ids[0]), lane = project?.tracks.first { $0.kind == .main }?.id
        let titles = clip.flatMap { c in lane.flatMap { timeline.point(at: c.start + Time(seconds: c.duration.seconds / 2), track: $0) } }
            .flatMap { timeline.menu(for: mouse(.rightMouseDown, $0, in: timeline)) }?.items.map(\.title) ?? []
        let inMenu = NSApp.mainMenu?.item(withTitle: "Clip")?.submenu?.items.map(\.title) ?? []
        check("Copy Grade and Paste Grade are in the timeline's menu and in Clip", ["Copy Grade", "Paste Grade"].allSatisfy { titles.contains($0) && inMenu.contains($0) }, "")
        go(to: .color, tab: "Grade")
    }

    // MARK: the Color panel's controls

    private func testColorControls(_ ids: [EntityID], _ session: EditorSession, _ check: (String, Bool, String) -> Void) async throws {
        await pick([ids[0]])
        _ = await until { self.inspector.shownLook?.id == "look_travel" }
        inspector.showTab("Curves")
        window?.contentView?.layoutSubtreeIfNeeded()
        let reset = panelButton("Reset channel"), curve = inspector.curveEditor
        check("Reset channel is off while the curve is straight", reset?.isEnabled == false, "")
        // A fine drag, with Option let go before the mouse and after it.
        for (order, keys) in [("Option first", NSEvent.ModifierFlags()), ("the mouse first", .option)] {
            var p = curve.place([0.5, 0.5])
            try touch(.leftMouseDown, p, in: curve, .option)
            for _ in 0..<20 {
                p.y += 2
                try touch(.leftMouseDragged, p, in: curve, .option)
            }
            func table() -> LookUniforms? { runtime.player.built?.live.current("look_travel") }
            await pause(0.15)
            let held = table()
            // The hand moves by a point while the key comes up.
            if keys.isEmpty { try touch(.leftMouseDragged, NSPoint(x: p.x + 1, y: p.y + 1), in: curve) }
            try touch(.leftMouseUp, p, in: curve, keys)
            let saved = await until { (self.inspector.shownLook?.curves["all"]?.count ?? 0) == 3 }
            let now = inspector.shownLook.map { LookUniforms($0) }
            check("A fine drag on the curve keeps what it showed, \(order) let go", saved && held != nil && now == held, "\(inspector.shownLook?.curves["all"] ?? [])")
            check("Reset channel is on once the curve bends, \(order)", await until { reset?.isEnabled == true }, "")
            _ = try await own("history.undo", [:])
            _ = await until { self.inspector.shownLook?.curves["all"] == nil }
        }

        // The same card, the same pitch and the same length of track in every tab.
        var pitches = Set<Int>(), lengths = Set<Int>()
        for tab in ["Adjust", "White", "HSL", "Style", "Film"] {
            inspector.showTab(tab)
            window?.contentView?.layoutSubtreeIfNeeded()
            let rows = inspector.allSubviews.compactMap { $0 as? ParameterRow }.filter { !$0.isHiddenOrHasHiddenAncestor && $0.allSubviews.contains { $0 is TrackSlider } }
            for r in rows { if let s = r.allSubviews.first(where: { $0 is TrackSlider }) { lengths.insert(Int(s.bounds.width.rounded())) } }
            for (a, b) in zip(rows, rows.dropFirst()) where a.superview === b.superview {
                pitches.insert(Int(abs(a.convert(NSPoint.zero, to: nil).y - b.convert(NSPoint.zero, to: nil).y).rounded()))
            }
        }
        check("Sliders are 32 pt apart and equally long in every tab", pitches == [32] && lengths.count == 1, "\(pitches.sorted()) apart, \(lengths.sorted()) long")
        inspector.showTab("Adjust")
        let plain = inspector.allSubviews.compactMap { $0 as? ParameterRow }.filter { !$0.isHiddenOrHasHiddenAncestor }.filter { r in !r.allSubviews.contains { ($0 as? NSImageView)?.image != nil } }
        check("Every row of Adjust has its icon", plain.isEmpty, "\(plain.count) without")

        // The tile of a look that was changed has a dot; after a reset the original is lit.
        let gallery = inspector.gallery
        _ = try await own("look.reset", ["id": .string("look_travel")])
        check("After a reset the original is lit", await until { self.look(of: ids[0])?.exposure == 0 && gallery.chosen == nil }, gallery.chosen ?? "none")
        if let name = gallery.names.first {
            await pick([ids[0]])
            gallery.onPick?(name)
            let picked = await until { gallery.chosen == name && !gallery.isChanged }
            if let id = look(of: ids[0])?.id { _ = try await own("look.update", ["id": .string(id.raw), "exposure": .number(3.5)]) }
            let dotted = await until { gallery.chosen == name && gallery.isChanged }
            check("A look that was changed on the clip has a dot after its name", picked && dotted, "\(name), picked \(picked)")
        }
    }

    // MARK: the levels

    private func testLevels(_ check: (String, Bool, String) -> Void) async throws {
        guard let section = inspector.allSubviews.compactMap({ $0 as? FoldingSection }).first(where: { $0.storageKey == "color.waveform" }) else { return check("The levels", false, "") }
        let view = inspector.waveform, wasOpen = section.isOpen
        section.isOpen = true
        window?.contentView?.layoutSubtreeIfNeeded()
        runtime.player.redrawFrame()
        let first = await until(4) { abs((view.light?.time ?? .zero).seconds - self.runtime.player.currentTime.seconds) < 0.05 && view.light != nil }
        let used = view.light?.range
        check("The levels show the frame on screen, 96 pt high", first && used != nil && view.bounds.height == 96, view.light?.says ?? "nothing read")
        let n = ShownLight.shared.count, began = ProcessInfo.processInfo.systemUptime
        runtime.player.play()
        await pause(1.2)
        // A busy computer takes a while to start the film.
        _ = await until(3) { ShownLight.shared.count - n > 2 }
        runtime.player.pause()
        let read = ShownLight.shared.count - n, most = Int((ProcessInfo.processInfo.systemUptime - began) * 10) + 2
        check("While the film plays they follow, at most ten times a second", read > 2 && read <= most, "\(read) of \(most)")
        let t = runtime.player.currentTime
        check("They stop at the frame the film stops at", await until(3) { view.light.map { abs($0.time.seconds - t.seconds) < 0.03 } == true }, "\(view.light?.time.seconds ?? -1) at \(t.seconds)")
        section.isOpen = false
        await pause(0.4)
        let quiet = ShownLight.shared.count
        runtime.player.redrawFrame()
        await pause(0.4)
        check("Folded away they read nothing, and stay folded", ShownLight.shared.count == quiet && FoldingSection.settings?.current.openSections["color.waveform"] == false, "")
        section.isOpen = wasOpen
    }

    // MARK: the Clip panel

    private func testAnswers(_ ids: [EntityID], _ film: Project, _ still: URL, _ session: EditorSession, _ check: (String, Bool, String) -> Void) async throws {
        go(to: .edit, tab: "Clip")
        let t = clip(project, ids[0])?.start ?? .zero
        _ = try await own("player.seek", ["time": .number(t.seconds + 0.2)])
        timeline.select([])
        func line() -> String { clipPanel.allSubviews.compactMap { $0 as? NSTextField }.first { $0.identifier?.rawValue == "clip.kind" }?.stringValue ?? "" }
        check("With nothing selected the panel says it follows the playhead", await until { line().hasPrefix("Under the playhead · ") }, line())
        await pick([ids[0]])
        check("A selected clip is named with its kind and length", line().hasPrefix("Footage · ") && line().hasSuffix(" s"), line())
        let sections = clipPanel.content.arrangedSubviews.compactMap { $0 as? FoldingSection }
        let order = sections.map(\.storageKey).filter { ["clip.speed", "clip.sound", "clip.crop", "clip.covers"].contains($0) }
        check("Speed, sound, fit and crop, then covers", order == ["clip.speed", "clip.sound", "clip.crop", "clip.covers"].filter(order.contains) && order.count >= 3, order.joined(separator: ", "))
        check("Headings have a rank: 15, 13 and 11", Theme.heading.pointSize == 15 && Theme.section.pointSize == 13 && Theme.small.pointSize == 11, "")

        // Right under the row of the button, with a spinner until the answer is there.
        func under(_ b: NSButton) -> Bool {
            guard let row = b.superview as? NSStackView, let column = row.superview as? NSStackView, let i = column.arrangedSubviews.firstIndex(of: row) else { return false }
            return column.arrangedSubviews.indices.contains(i + 1) && column.arrangedSubviews[i + 1] === clipPanel.answerLine
        }
        func button(_ title: String) -> NSButton? { clipPanel.allSubviews.compactMap { $0 as? NSButton }.first { $0.title == title } }
        var two = ids
        for (title, key, doing) in [("Find pauses", "clip.trackSound", "Looking for pauses…"), ("Check for faces", "clip.covers", "Looking for faces…")] {
            if key == "clip.covers" {
                two = try await stills(film, still, session)
                await pick(Array(two.prefix(1)))
                _ = await until { button(title) != nil }
            }
            guard let sec = clipPanel.allSubviews.compactMap({ $0 as? FoldingSection }).first(where: { $0.storageKey == key }), let b = button(title) else { check("\(title) is there", false, ""); continue }
            let open = sec.isOpen
            sec.isOpen = true
            b.performClick(nil)
            let busy = clipPanel.answer?.isBusy == true && !clipPanel.answerLine.spinner.isHidden, said = clipPanel.answerLine.label.stringValue, close = under(b)
            let done = await until(30) { self.clipPanel.answer?.isBusy == false }, words = clipPanel.answerLine.label.stringValue
            let now = button(title).map(under) ?? false
            check("\(title) answers under its own row, with a spinner while it looks", busy && said == doing && close && done && now && clipPanel.answerLine.spinner.isHidden, "“\(said)” then “\(words)”")
            check("\(title) answers in plain words", !words.isEmpty && !["job", "chunk", "overlap", "audio.", "face."].contains { words.contains($0) } && done && clipPanel.answer?.failed == false, words)
            sec.isOpen = open
        }
        await pick(Array(two.suffix(1)))
        check("The answer goes when another clip is picked", clipPanel.answer == nil && clipPanel.answerLine.superview == nil, clipPanel.answer?.text ?? "")
    }

    /// Two still pictures in place of the film. Faces are looked for in ten
    /// seconds of a video at a time, which takes CI a minute; a still is one look.
    func stills(_ film: Project, _ png: URL, _ session: EditorSession) async throws -> [EntityID] {
        let gray = NSImage(size: NSSize(width: 320, height: 240), flipped: false) { r in NSColor.gray.setFill(); r.fill(); return true }
        guard let data = gray.tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0) })?.representation(using: .png, properties: [:]),
              let main = film.tracks.first(where: { $0.kind == .main }) else { throw EditorError.invalid("No still picture could be made") }
        try data.write(to: png)
        let made = try await own("media.import", ["paths": .array([.string(png.path)])])
        guard let id = made["added"]?.arrayValue?.first?["id"]?.stringValue else { throw EditorError.invalid("The still picture did not import") }
        let clips: [EntityID] = ["travel_still_one", "travel_still_two"]
        await perform([RemoveClips(ids: film.tracks.flatMap(\.clips).map(\.id))] as [any EditorCommand] + clips.enumerated().map { i, c in
            AddClip(track: main.id, asset: EntityID(id), start: Time(seconds: Double(i)), sourceDuration: Time(seconds: 1), id: c)
        }, in: session)
        _ = await until { clips.allSatisfy { self.clip(self.project, $0) != nil } }
        return clips
    }

    private func testEffectMenu(_ ids: [EntityID], _ check: (String, Bool, String) -> Void) async throws {
        showTab("Effects")
        await pick([ids[0]])
        guard let pop = await steady({ self.effectsPanel.controls["effect.add"] as? NSPopUpButton }) else { return check("The effects menu", false, "") }
        let items = pop.itemArray, heads = items.filter(\.isSectionHeader).map(\.title)
        check("Effects are grouped by kind, and Look for new effects comes last", heads.first == "For the whole clip" && heads.count > 1 && items.last?.title == EffectsInspectorView.lookForNew
              && !items.contains { $0.title.contains("(") }, heads.joined(separator: ", "))
        // A transport button is not amber after it was pressed.
        let bar = stage.allSubviews.compactMap { $0 as? SoftButton }.filter { $0.look == .bare && !$0.isHiddenOrHasHiddenAncestor && $0.isEnabled && ($0.cell as? NSButtonCell)?.showsStateBy.isEmpty == true }
        if let b = bar.first {
            await Hands.click(b)
            await pause(0.1)
            check("A transport button goes dark again after a real click", b.color != Theme.you, b.toolTip ?? "")
            runtime.player.pause()
        } else { check("A transport button to click", false, "") }
    }

    private func testTypedKeyframe(_ ids: [EntityID], _ session: EditorSession, _ check: (String, Bool, String) -> Void) async throws {
        guard let c = clip(project, ids[0]) else { return }
        await perform([AssignLook(look: nil, clips: [c.id])], in: session)
        _ = try await own("clip.removeKeyframes", ["clip": .string(c.id.raw)])
        let t = (c.start + Time(seconds: c.duration.seconds / 2)).snapped(to: project?.settings.frameRate ?? .fps30)
        _ = try await own("player.seek", ["time": .number(t.seconds)])
        showTab("Effects")
        await pick([ids[0]])
        _ = await until { self.effectsPanel.playhead == t && self.effectsPanel.place?.keys[.scale]?.keyframeState == .off }
        guard let f = await steady({ self.effectsPanel.place?.fields[.scale] }), let key = effectsPanel.place?.keys[.scale] else { return check("A number and its diamond", false, "") }
        let p = NSPoint(x: f.bounds.midX, y: f.bounds.midY)
        try touch(.leftMouseDown, p, in: f)
        try touch(.leftMouseUp, p, in: f)
        if let editor = window?.firstResponder as? NSTextView, editor.delegate === f {
            editor.selectAll(nil)
            editor.insertText("137", replacementRange: editor.selectedRange())
        }
        await Hands.click(key)
        let kept = await until { self.clip(self.project, c.id)?.keyframes["scale"]?.first?.value == 1.37 }
        check("A number typed and then the diamond clicked makes a keyframe of that number", kept, "\(clip(project, c.id)?.keyframes["scale"]?.map(\.value) ?? [])")
        let half = effectsPanel.place?.keys[.scale]
        _ = await until { half?.keyframeState == .here }
        let there = half?.toolTip
        await pick([ids[0], ids[1]])
        let partly = await until { self.effectsPanel.place?.keys[.scale]?.isPartly == true }, tip = effectsPanel.place?.keys[.scale]?.toolTip ?? ""
        check("The diamond says what a click does, also when only some clips have a keyframe", there?.hasSuffix("Click to remove it") == true && partly && tip.hasSuffix("Click to add the missing ones"), "\(there ?? ""); \(tip)")
    }

    /// A clip a little above the middle, pulled sideways by a hand that is not quite steady.
    private func testTrembling(_ ids: [EntityID], _ session: EditorSession, _ check: (String, Bool, String) -> Void) async throws {
        guard let c = clip(project, ids[0]) else { return }
        _ = try await own("clip.removeKeyframes", ["clip": .string(c.id.raw)])
        _ = try await own("clip.setTransform", ["ids": .array([.string(c.id.raw)]), "x": .number(0.3), "y": .number(0.49), "scale": .number(0.5)])
        await pick([ids[0]])
        let picture = playerView.overlay
        picture.mode = .transform
        _ = await until { self.clip(self.project, c.id)?.transform.y == 0.49 && picture.outlines.contains { $0.part == .clip } }
        picture.layoutSubtreeIfNeeded()
        guard let corners = picture.outlines.first(where: { $0.part == .clip })?.corners, corners.count == 4 else { return check("A clip to pull", false, "") }
        var p = NSPoint(x: corners.map(\.x).reduce(0, +) / 4, y: corners.map(\.y).reduce(0, +) / 4), seen: [Double] = []
        let level = p.y
        try touch(.leftMouseDown, p, in: picture)
        for i in 0..<12 {
            p.x += 3
            p.y = level + (i % 2 == 0 ? 0 : 1)
            try touch(.leftMouseDragged, p, in: picture)
            guard let (_, args) = picture.drag?.command else { continue }
            let all = [args] + (args["commands"]?.arrayValue ?? []).compactMap { $0["args"]?.objectValue }
            seen += all.compactMap { $0["y"]?.doubleValue }
        }
        picture.putBack()
        try touch(.leftMouseUp, p, in: picture)
        check("Near the middle the other axis does not flicker in a straight drag", seen.count > 9 && Set(seen).count == 1, "\(seen)")
    }

    // MARK: the accent

    private func testAccentInFilm(_ session: EditorSession, _ check: (String, Bool, String) -> Void) async throws {
        go(to: .color, tab: "Accent")
        await perform([SetAccent(mode: "none")], in: session)
        func button(_ title: String) -> NSButton? { accentPanel.allSubviews.compactMap { $0 as? NSButton }.first { $0.title == title } }
        func says(_ text: String) -> Bool { accentPanel.allSubviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == text } }
        check("Clear is off while no accent is saved", await until { button("Clear")?.isEnabled == false }, "")
        var made: [EntityID] = []
        for i in 0..<2 {
            let id: EntityID = i == 0 ? "travel_one" : "travel_two"
            _ = try await own("layer.create", ["engine": .string("text"), "id": .string(id.raw), "values": .object(["text": .string("Travel"), "color": .string("#E8553D")])])
            made.append(id)
        }
        await perform([SetAccent(mode: "solid", stops: ["#E8553D"])], in: session)
        _ = await until { self.project?.accent?.acc == "#E8553D" && self.project?.media.contains { $0.id == made[1] } == true }
        let count = project?.accentLayers.count ?? 0, before = await steps()
        check("The accent panel starts from the film's color and counts who wears it",
              await until { self.accentPanel.colorFields[0].hex.uppercased() == "#E8553D" && says("Used by \(count) layers.") } && count >= 2, "\(count) layers, \(accentPanel.colorFields[0].hex)")
        func colors() -> [String] { project?.media.filter { made.contains($0.id) }.compactMap { $0.layer?.params.first { $0.name == "color" }?.value.string?.uppercased() } ?? [] }
        accentPanel.colorFields[0].hex = "#00AAFF"
        accentPanel.colorFields[0].onChange?("#00AAFF", true)
        button("Use in film")?.performClick(nil)
        let changed = await until { colors() == ["#00AAFF", "#00AAFF"] && self.project?.accent?.acc == "#00AAFF" }, n = await steps() - before
        let said = await until { says("Changed \(count) layers.") }
        check("Use in film recolors the layers that wear the accent, in one step, and says so", changed && n == 1 && said, "\(colors()), \(n) steps")
        check("Clear is on once an accent is saved", button("Clear")?.isEnabled == true, "")
        _ = try await own("history.undo", [:])
        check("One undo brings the accent and the layers back", await until { colors() == ["#E8553D", "#E8553D"] && self.project?.accent?.acc == "#E8553D" }, "\(colors())")
    }
}

extension Project {
    /// The same clips, looks and colors: what these checks change.
    func sameFilm(as o: Project) -> Bool { tracks == o.tracks && looks == o.looks && accent == o.accent && media == o.media }
}

#if DEBUG
extension MainWindowController {
    /// These checks alone, on the project that is open.
    func travelTool() -> Tool {
        let w = AppBox(value: self)
        return Tool("ui.travelTest", .manage, "Run the self-test's checks of Color and the inspector on the open project. They undo what they change.", [
            Parameter("press", .string, "Only press the button with this title, for a picture"),
            Parameter("play", .number, "Only play this many seconds in Color, with the levels shown and folded in turns, and measure both"),
            Parameter("job", .number, "Only start a job that stays at this part of the way, 0 to 1, until it is cancelled or a minute is over"),
        ]) { _, args in
            if let seconds = try args.double("play") {
                guard seconds >= 0.1, seconds <= 120 else { throw EditorError.invalid("play is a number of seconds from 0.1 to 120", parameter: "play") }
                return try await w.value.levelsCost(seconds)
            }
            if let part = try args.double("job") {
                return .object(["jobId": .string(await w.value.runtime.jobs.start("ui.travelTest") { job in
                    await job.progress(part)
                    try await Task.sleep(nanoseconds: 60_000_000_000)
                    return .null
                })])
            }
            if let title = try args.string("press") {
                return await MainActor.run {
                    let all = w.value.window?.contentView?.allSubviews.compactMap { $0 as? NSButton }.filter { $0.title == title } ?? []
                    let b = all.first { !$0.isHiddenOrHasHiddenAncestor } ?? all.first
                    // One in a folded section: open it first.
                    var v: NSView? = b
                    while let s = v { (s as? FoldingSection)?.isOpen = true; v = s.superview }
                    w.value.window?.contentView?.layoutSubtreeIfNeeded()
                    b?.performClick(nil)
                    if let b { b.scrollToVisible(b.bounds.insetBy(dx: 0, dy: -60)) }
                    return .object(["pressed": .bool(b != nil)])
                }
            }
            return try await EditContext.$current.withValue(EditContext(author: .person)) { try await w.value.travelChecks() }
        }
    }

    /// What the levels cost while the film plays: pictures made a second, how late
    /// the main thread comes back from a sleep of 4 ms, and the processor's time.
    private func levelsCost(_ seconds: Double) async throws -> JSONValue {
        guard let session = openSession, runtime.player.duration > .zero else { throw EditorError.invalid("Open a project with a film first") }
        var out: [JSONValue] = []
        try await travelling(in: session) { out = try await levelsRounds(seconds) }
        return .object(["rounds": .array(out)])
    }

    private func levelsRounds(_ seconds: Double) async throws -> [JSONValue] {
        go(to: .color, tab: "Grade")
        guard let section = inspector.allSubviews.compactMap({ $0 as? FoldingSection }).first(where: { $0.storageKey == "color.waveform" }) else { throw EditorError.invalid("The levels are not in the window") }
        let wasOpen = section.isOpen
        defer {
            section.isOpen = wasOpen
            if (try? still()) != nil { runtime.player.pause() }
        }
        var out: [JSONValue] = []
        for round in 0..<6 {
            section.isOpen = round % 2 == 1
            _ = try await own("player.seek", ["time": .number(0)])
            await pause(0.5)
            runtime.player.play()
            await pause(0.5)
            let made = PlayerController.picturesMade, read = ShownLight.shared.count, at = runtime.player.currentTime.seconds
            let began = ProcessInfo.processInfo.systemUptime, used = clock()
            var late: [Double] = []
            while ProcessInfo.processInfo.systemUptime - began < seconds {
                try still()
                let t = ProcessInfo.processInfo.systemUptime
                try? await Task.sleep(nanoseconds: 4_000_000)
                late.append((ProcessInfo.processInfo.systemUptime - t) * 1000 - 4)
            }
            let took = ProcessInfo.processInfo.systemUptime - began
            guard !late.isEmpty else { throw EditorError.invalid("Nothing was measured. Play longer", parameter: "play") }
            late.sort()
            func number(_ v: Double) -> JSONValue { .number((v * 100).rounded() / 100) }
            out.append(.object(["levels": .bool(section.isOpen), "picturesASecond": number(Double(PlayerController.picturesMade - made) / took),
                                "readsASecond": number(Double(ShownLight.shared.count - read) / took),
                                "filmASecond": number((runtime.player.currentTime.seconds - at) / took),
                                "processor": number(Double(clock() - used) / Double(CLOCKS_PER_SEC) / took),
                                "mainLateMedianMs": number(late[late.count / 2]), "mainLateP99Ms": number(late[late.count * 99 / 100])]))
            runtime.player.pause()
        }
        return out
    }

    private func travelChecks() async throws -> JSONValue {
        var out: [JSONValue] = [], last = Date()
        func note(_ name: String, _ ok: Bool, _ says: String) {
            out.append(.string((ok ? "ok    " : "FAIL  ") + String(format: "%.1f s  ", -last.timeIntervalSinceNow) + name + (says.isEmpty ? "" : ": " + says)))
            last = Date()
        }
        // What was checked before something threw still counts.
        do { try await testTravel(note) } catch { note("The checks came to their end", false, "\(error)") }
        return .object(["checks": .array(out)])
    }
}
#endif
