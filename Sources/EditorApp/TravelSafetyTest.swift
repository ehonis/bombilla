import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// What could go wrong around a grade and an answer: a held button, several
/// clips with grades of their own, a locked track, a file that is gone, two
/// jobs at once, a window nobody sees.
extension MainWindowController {
    typealias Check = (String, Bool, String) -> Void

    func testTravelSafely(_ ids: [EntityID], _ plain: [any EditorCommand], _ session: EditorSession, _ check: Check) async throws {
        try await travelling(in: session) {
            await perform(plain, in: session)
            try await testOriginalStaysHere(ids, session, check)
            try await testHoldEnds(ids, session, check)
            try await testUnseenLevels(check)
        }
        try await travelling(in: session) {
            await perform(plain, in: session)
            try await testMixedGrades(session, check)
        }
        try await travelling(in: session) {
            await perform(plain, in: session)
            try await testLocked(ids, session, check)
            try await testRefusedChoice(ids, session, check)
            try await testPasteTwice(ids, session, check)
            try await testLostLUT(ids, session, check)
        }
        try await travelling(in: session) { try await testAnswersStayHome(ids, session, check) }
        try await travelling(in: session) {
            await perform(plain, in: session)
            try await testTitleOverGrade(ids, session, check)
        }
        try await travelling(in: session) { try await testKnownCauses(ids, session, check) }
        try await travelling(in: session) { try await testWhiteIsNoAccent(session, check) }
        try await travelling(in: session) {
            await perform(plain, in: session)
            try await testOtherVersion(ids, session, check)
        }
        try await testFaultIsPutBack(ids, session, check)
        // Last, as it closes the film and opens it again.
        try await testInputStaysHome(ids, session, check)
    }

    private func grade(_ id: EntityID, _ exposure: Double, on clips: [EntityID], in session: EditorSession) async {
        var look = Look(id: id, name: id.raw.capitalizedFirst)
        look.exposure = exposure
        await perform([PutLook(look: look), AssignLook(look: id, clips: clips)], in: session)
        _ = await until { clips.allSatisfy { self.look(of: $0)?.id == id } }
    }

    /// Pulls a slider sideways with the mouse; `letGo` false leaves it held.
    private func pull(_ name: String, by dx: CGFloat, letGo: Bool = true) async throws {
        guard let s = await steady({ self.slider(name, in: self.inspector) }) else { throw EditorError(.notFound, "No slider \(name)") }
        var p = knob(s)
        try touch(.leftMouseDown, p, in: s)
        for _ in 0..<6 {
            p.x += dx / 6
            try touch(.leftMouseDragged, p, in: s)
        }
        if letGo { try touch(.leftMouseUp, p, in: s) }
    }

    // MARK: what is held stays in the window

    /// A frame as an agent gets it, and a still as it is saved.
    private func taken(_ t: Time) async throws -> [Data] {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-held-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        let r = try await own("frame.capture", ["time": .number(t.seconds), "maxWidth": .number(240)])
        _ = try await own("export.still", ["time": .number(t.seconds), "width": .number(240), "path": .string(file.path)])
        return [Data((r["images"]?.arrayValue?.first?["data"]?.stringValue ?? "").utf8), try Data(contentsOf: file)]
    }

    private func testOriginalStaysHere(_ ids: [EntityID], _ session: EditorSession, _ check: Check) async throws {
        go(to: .color, tab: "Grade")
        // Without HDR the player's picture is the very one that is exported.
        await perform([SetProjectSettings(dynamicRange: .sdr)], in: session)
        await grade("held", 45, on: [ids[0]], in: session)
        await pick([ids[0]])
        let t = (clip(project, ids[0])?.start ?? .zero) + Time(seconds: 0.2), hold = inspector.hold
        _ = try await own("player.seek", ["time": .number(t.seconds)])
        _ = await until { hold.isEnabled && self.runtime.player.currentTime == t }
        let graded = try await taken(t), p = NSPoint(x: hold.bounds.midX, y: hold.bounds.midY)
        func key(_ type: NSEvent.EventType) {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0,
                             context: nil, characters: "\\", charactersIgnoringModifiers: "\\", isARepeat: false, keyCode: 42).map { NSApp.postEvent($0, atStart: false) }
        }
        let ways: [(String, (Bool) throws -> Void)] = [
            ("the mouse", { try self.touch($0 ? .leftMouseDown : .leftMouseUp, p, in: hold) }),
            ("the key", { key($0 ? .keyDown : .keyUp) }),
            ("VoiceOver", { if $0 != hold.isHeld { _ = hold.accessibilityPerformPress() } }),
        ]
        /// Whether the table on screen holds the grade, or the same look switched off.
        func shows(_ on: Bool) -> Bool {
            guard var l = look(of: ids[0]) else { return false }
            l.enabled = on
            return runtime.player.built?.live.current("held") == LookUniforms(l)
        }
        for (name, way) in ways {
            comeForward()
            try way(true)
            let off = await until { self.isWithoutLooks && shows(false) }, lit = hold.contentTintColor == Theme.you, during = try await taken(t)
            try way(false)
            let on = await until { !self.isWithoutLooks && shows(true) }
            check("Compare is lit while the original shows, held with \(name), and not after", lit && hold.contentTintColor == nil, "lit \(lit)")
            check("Held with \(name), the original shows here, and a saved still and an agent's frame keep the grade", off && on && during == graded, "original \(off), grade \(on), same \(zip(during, graded).map { $0 == $1 })")
        }
        try await pull("exposure", by: 60, letGo: false)
        let moved = await until { self.runtime.player.built?.live.current("held") != self.look(of: ids[0]).map { LookUniforms($0) } }
        let during = try await taken(t)
        if let s = slider("exposure", in: inspector) { try touch(.leftMouseUp, knob(s), in: s) }
        check("A slider still held changes no saved still either", moved && during == graded, "moved \(moved)")
        _ = await until { self.look(of: ids[0])?.exposure != 45 }

        // The levels are the player's picture, not one made for somebody else.
        guard let fold = inspector.allSubviews.compactMap({ $0 as? FoldingSection }).first(where: { $0.storageKey == "color.waveform" }) else { return }
        fold.isOpen = true
        _ = await until(4) { abs((self.inspector.waveform.light?.time ?? .zero).seconds - t.seconds) < 0.03 && self.inspector.waveform.light != nil }
        await pause(0.4)
        let n = ShownLight.shared.count, far = (project?.duration.seconds ?? 2) * 0.8
        _ = try await own("frame.capture", ["time": .number(far), "maxWidth": .number(240)])
        if let built = runtime.player.built { _ = try? await FrameCapture.timelineFrame(built, at: Time(seconds: far).snapped(to: built.frameRate), maxWidth: 240) }
        await pause(0.3)
        check("A frame taken elsewhere leaves the levels at the one on screen", abs((inspector.waveform.light?.time.seconds ?? -1) - t.seconds) < 0.03, "\(inspector.waveform.light?.time.seconds ?? -1) at \(t.seconds), \(ShownLight.shared.count - n) read")
    }

    // MARK: the hold and its button let go together

    private func testHoldEnds(_ ids: [EntityID], _ session: EditorSession, _ check: Check) async throws {
        let hold = inspector.hold, p = NSPoint(x: hold.bounds.midX, y: hold.bounds.midY)
        func down() async throws -> Bool {
            comeForward()
            try touch(.leftMouseDown, p, in: hold)
            return await until { hold.isHeld && self.isWithoutLooks }
        }
        func up() -> Bool { !hold.isHeld && !isWithoutLooks && hold.contentTintColor == nil }
        await pick([ids[0]])
        _ = await until { hold.isEnabled }

        /// Once more when another app came to the front in that moment.
        func space() async -> Bool {
            for _ in 0..<3 {
                comeForward()
                window?.makeFirstResponder(hold)
                await Hands.press("space", letGo: false)
                if await until(1, { hold.isHeld && self.isWithoutLooks }) { return true }
            }
            return false
        }
        // ⌘Tab: nobody says here that the key came up.
        let one = await space()
        windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
        let gone = up(), again = await space()
        hold.letGo()
        check("A window that is no longer in front lets the original go, and the next press works", one && gone && again && up(), "held \(one), let go \(gone), again \(again)")
        _ = hold.accessibilityPerformPress()
        let spoken = hold.isHeld
        windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
        let quiet = up()
        _ = hold.accessibilityPerformPress()
        let next = hold.isHeld && isWithoutLooks
        _ = hold.accessibilityPerformPress()
        check("The same with VoiceOver, where one press holds it", spoken && quiet && next && up(), "")

        window?.contentView?.layoutSubtreeIfNeeded()
        window?.makeFirstResponder(hold)
        let ringed = try await down()
        try touch(.leftMouseUp, p, in: hold)
        check("The mouse holds it also when Tab had put the ring on it", ringed && up(), "held \(ringed)")

        var ok = try await down()
        go(to: .edit)
        let left = up()
        check("Leaving Color with the mouse still down lets the original go", ok && left, "held \(ok), let go \(left)")
        try touch(.leftMouseUp, p, in: hold)
        go(to: .color, tab: "Grade")
        window?.contentView?.layoutSubtreeIfNeeded()

        ok = try await down()
        await perform([AssignLook(look: nil, clips: [ids[0]])], in: session)
        let taken = await until { !hold.isEnabled && up() }
        check("A grade taken away while the original is held lets it go", ok && taken, "held \(ok), let go \(up())")
        try touch(.leftMouseUp, p, in: hold)
        _ = try await own("history.undo", [:])
        _ = await until { hold.isEnabled }
        await grade("other", 10, on: [ids[1]], in: session)
        ok = try await down()
        timeline.select([ids[1]])
        let other = await until { self.lastPanelTarget == [ids[1]] && up() }
        try touch(.leftMouseUp, p, in: hold)
        ok = try await down() && ok
        try touch(.leftMouseUp, p, in: hold)
        check("Another clip lets it go too, and the next press works there", ok && other && up(), "")
    }

    // MARK: several clips with grades of their own

    private func testMixedGrades(_ session: EditorSession, _ check: Check) async throws {
        // Ids that sort the other way round than the film.
        guard let p = project, let main = p.tracks.first(where: { $0.kind == .main }), let c = main.clips.first(where: { clip in p.media.contains { $0.id == clip.asset && !$0.isImage } }) else { return }
        let one: EntityID = "zulu", two: EntityID = "alpha", at = main.end, long = Time(seconds: 1).snapped(to: p.settings.frameRate)
        let half = Time.min(long, c.sourceDuration)
        await perform([AddClip(track: main.id, asset: c.asset, start: at, sourceStart: c.sourceStart, sourceDuration: half, id: one),
                       AddClip(track: main.id, asset: c.asset, start: at + half, sourceStart: c.sourceStart, sourceDuration: half, id: two)], in: session)
        await grade("ours", 24, on: [one], in: session)
        go(to: .color, tab: "Grade")
        func seek(_ t: Time) async throws {
            _ = try await own("player.seek", ["time": .number(t.seconds)])
            _ = await until { self.timeline.playhead == t }
        }
        func notes() -> String { inspector.allSubviews.compactMap { $0 as? NSTextField }.first { $0.stringValue.hasPrefix("These clips have different grades.") && !$0.isHiddenOrHasHiddenAncestor }?.stringValue ?? "" }
        func changed(_ act: () async throws -> Void) async throws -> Int {
            let n = await steps()
            try await act()
            _ = await until { await self.steps() > n }
            await pause(0.2)
            return await steps() - n
        }

        try await seek(.zero)
        await pick([one, two])
        check("Of several clips away from the playhead the first in the film is active, not the first by id", lastPanelTarget.first == one && inspector.shownLook?.id == "ours", "\(lastPanelTarget.map(\.raw))")
        var n = try await changed { try await pull("exposure", by: 20) }
        check("With different grades a slider changes the active clip's, and the other stays without", n == 1 && look(of: one)?.id == "ours" && look(of: one)?.exposure != 24 && look(of: two) == nil && notes().contains(MainWindowController.format(at)), "\(n) steps, “\(notes())”")
        _ = try await own("history.undo", [:])

        try await seek(at + half)
        let moved = await until { self.lastPanelTarget.first == two && self.inspector.shownLook == nil }
        try await press("alt+cmd+c")
        let same = await until { self.copiedGrade != nil && self.copiedGrade?.look == nil }
        check("The clip under the playhead is the active one, for the panel and for Copy Grade", moved && same, "\(lastPanelTarget.map(\.raw)), copied \(copiedGrade?.look?.name ?? "the original")")
        let words = notes()
        n = try await changed { try await pull("exposure", by: 20) }
        check("An active clip without a grade gets one alone, and nobody's own is dropped", n == 1 && look(of: one)?.id == "ours" && look(of: one)?.exposure == 24 && look(of: two) != nil && look(of: two)?.id != "ours" && words.contains("alone"),
              "\(n) steps, \(look(of: one)?.id.raw ?? "none") and \(look(of: two)?.id.raw ?? "none"), “\(words)”")
        _ = try await own("history.undo", [:])
        check("One undo takes it back", await until { self.look(of: two) == nil && self.look(of: one)?.exposure == 24 }, "")

        await perform([AssignLook(look: nil, clips: [one])], in: session)
        _ = await until { self.inspector.shownLook == nil && notes().isEmpty }
        n = try await changed { try await pull("exposure", by: 20) }
        check("Clips without a grade still get one together", n == 1 && look(of: one) != nil && look(of: one)?.id == look(of: two)?.id, "\(n) steps")
    }

    // MARK: locked tracks, the same grade twice, a lost file

    private func testLocked(_ ids: [EntityID], _ session: EditorSession, _ check: Check) async throws {
        guard let main = project?.tracks.first(where: { $0.kind == .main }) else { return }
        go(to: .color, tab: "Grade")
        await grade("locked", 15, on: Array(ids.prefix(2)), in: session)
        await pick([ids[0]])
        try await press("alt+cmd+c")
        _ = await until { self.copiedGrade?.look?.id == "locked" }
        await perform([AssignLook(look: nil, clips: [ids[1]]), SetTrack(id: main.id, locked: true)], in: session)
        _ = await until { self.project?.tracks.first { $0.id == main.id }?.locked == true }
        await pick([ids[1]])
        let before = await currentProject(), n = await steps(), menu = NSMenu()
        addGradeItems(to: menu)
        let paste = menu.items.last, app = NSApp.mainMenu?.item(withTitle: "Clip")?.submenu?.items.first { $0.title == "Paste Grade" }
        let inApp = app.map { ($0.target as? NSMenuItemValidation)?.validateMenuItem($0) ?? true }
        try await press("alt+cmd+v")
        func refused(_ tool: String, _ args: [String: JSONValue]) async throws -> Bool {
            do { _ = try await own(tool, args); return false } catch let e as EditorError { return e.code == .locked }
        }
        let clip = JSONValue.array([.string(ids[1].raw)]), look = JSONValue.string("locked")
        let all = [try await refused("ui.pasteGrade", [:]), try await refused("look.assign", ["look": look, "clips": clip]), try await refused("look.duplicate", ["look": look, "clips": clip]),
                   try await refused("look.assign", ["look": look, "tracks": .array([.string(main.id.raw)])])]
        await pause(0.2)
        let after = await currentProject()
        check("A locked track takes no grade, from a menu, a key or a tool", paste?.isEnabled == false && paste?.toolTip?.contains("is locked") == true && inApp == false && all == [true, true, true, true] && after == before,
              "menu \(paste?.toolTip ?? "on"), refused \(all), \(await steps() - n) steps")
        await perform([SetTrack(id: main.id, locked: false), AssignLook(look: "locked", clips: [ids[1]]), SetTrack(id: main.id, locked: true)], in: session)
        await pick([ids[0]])
        let apart = inspector.sharing.menu?.items.first { $0.title == "Change Only This Clip" }
        check("Nor can a clip on it get a look of its own, and the menu says why", await until { apart?.isEnabled == false && apart?.toolTip?.contains("is locked") == true }, apart?.toolTip ?? "no item")
        await perform([SetTrack(id: main.id, locked: false)], in: session)
        _ = await until { self.project?.tracks.first { $0.id == main.id }?.locked == false }
    }

    private func testPasteTwice(_ ids: [EntityID], _ session: EditorSession, _ check: Check) async throws {
        await pick([ids[0]])
        var n = await steps()
        try await press("alt+cmd+v")
        let told = await until { self.toast.text == "This clip has that grade already" }
        check("A grade pasted where it came from is no step to undo", await steps() == n && told, "\(await steps() - n) steps, \(toast.text)")
        _ = try await own("look.update", ["id": .string("locked"), "name": .string("Evening")])
        await perform([AssignLook(look: nil, clips: [ids[1]])], in: session)
        _ = await until { self.look(of: ids[0])?.name == "Evening" && self.look(of: ids[1]) == nil }
        await pick([ids[1]])
        n = await steps()
        try await press("alt+cmd+v")
        let said = await until { self.toast.text == "Pasted “Evening” on 1 clip. 2 clips share it now" }
        check("After a paste it says that they share the look, by the name it has now", await steps() == n + 1 && said, toast.text)
    }

    private func testLostLUT(_ ids: [EntityID], _ session: EditorSession, _ check: Check) async throws {
        let dir = FileManager.default.temporaryDirectory, cube = dir.appendingPathComponent("bombilla-travel-\(UUID().uuidString).cube")
        defer { try? FileManager.default.removeItem(at: cube) }
        try "LUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n0.9 0.9 0.9\n".write(to: cube, atomically: true, encoding: .utf8)
        _ = try await own("look.setLUT", ["look": .string("locked"), "path": .string(cube.path)])
        await pick([ids[0]])
        _ = await until { self.look(of: ids[0])?.lut != nil }
        try await press("alt+cmd+c")
        _ = await until { self.copiedGrade?.look?.lut != nil }
        guard let lut = copiedGrade?.look?.lut else { return check("A grade with a LUT", false, "") }
        _ = try await own("look.remove", ["id": .string("locked")])
        _ = await until { self.look(of: ids[0]) == nil }
        let file = ProjectFiles(package: session.url).url(lut.file), away = dir.appendingPathComponent("bombilla-away-\(UUID().uuidString).cube")
        try FileManager.default.moveItem(at: file, to: away)
        let n = await steps()
        try await press("alt+cmd+v")
        let told = await until { self.toast.text.contains("is missing from the project, so nothing was pasted") }, none = await steps() - n
        try FileManager.default.moveItem(at: away, to: file)
        try await press("alt+cmd+v")
        let back = await until { self.look(of: ids[0])?.lut == lut }
        check("A grade whose LUT file is gone is not pasted and says so; with the file it is", told && none == 0 && back, "\(none) steps, \(toast.text)")
    }

    // MARK: the levels of a window nobody sees

    private func testUnseenLevels(_ check: Check) async throws {
        guard let w = window, let fold = inspector.allSubviews.compactMap({ $0 as? FoldingSection }).first(where: { $0.storageKey == "color.waveform" }) else { return }
        let view = inspector.waveform
        fold.isOpen = true
        _ = await until { view.watching }
        w.orderOut(nil)
        let off = await until { !view.watching }
        await pause(0.3)
        let n = ShownLight.shared.count
        for _ in 0..<5 { runtime.player.redrawFrame(); await pause(0.05) }
        await pause(0.2)
        let read = ShownLight.shared.count - n
        // Somewhere else by the time it is back: what shows then is that frame.
        let t = Time(seconds: 0.5).snapped(to: project?.settings.frameRate ?? .fps30)
        _ = try await own("player.seek", ["time": .number(t.seconds)])
        comeForward()
        let fresh = await until(4) { view.watching && abs((view.light?.time.seconds ?? -1) - t.seconds) < 0.03 }
        check("With the window gone the levels read nothing, and are fresh when it is back", off && read == 0 && fresh, "\(read) read, fresh \(fresh)")
    }

    // MARK: answers

    private func testAnswersStayHome(_ ids: [EntityID], _ session: EditorSession, _ check: Check) async throws {
        go(to: .edit, tab: "Clip")
        guard let c = clip(project, ids[0]) else { return }
        _ = try await own("player.seek", ["time": .number(c.start.seconds + 0.1)])
        func button(_ title: String) -> NSButton? { clipPanel.allSubviews.compactMap { $0 as? NSButton }.first { $0.title == title } }
        func push(_ title: String) async throws {
            guard let b = await steady({ button(title) }) else { throw EditorError(.notFound, "No button \(title)") }
            try click(b)
        }
        func click(_ b: NSButton) throws {
            guard openSession === session else { throw EditorError(.conflict, "Another project was opened, so the checks stopped") }
            b.performClick(nil)
        }

        #if DEBUG
        // Somebody else runs the same tool, and is much further. A job of a set length, which
        // only the debug tool starts (`whoStartsAJobIsToldItsId` holds the rule in every build):
        // one that looks for faces is done at once when they were found before.
        await pick([ids[0]])
        guard let b = await steady({ button("Check for faces") }), let name = b.identifier?.rawValue else { return check("Check for faces is there", false, "") }
        func running() async -> [JobCenter.Info] { await runtime.jobs.list().filter { $0.kind == "ui.travelTest" && $0.state == .running } }
        clipPanel.ask("ui.travelTest", ["job": .number(0.1)], from: name, "Looking") { _ in "Done." }
        _ = await until { await running().count == 1 }
        _ = try await own("ui.travelTest", ["job": .number(0.77)])
        var said = Set<String>()
        for _ in 0..<14 { await pause(0.1); said.insert(clipPanel.answer?.text ?? "none") }
        check("How far it is, is this press's own job and not another's", said == ["Looking…", "Looking… 10%"] || said == ["Looking… 10%"], said.sorted().joined(separator: ", "))
        for job in await running() { try? await runtime.jobs.cancel(job.id) }
        _ = await until { self.clipPanel.answer?.isBusy == false }
        check("One that was stopped says so, in no other words", clipPanel.answer?.text == "Stopped.", clipPanel.answer?.text ?? "none")
        #endif

        // Without a face, on a picture that has none.
        let still = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-still-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: still) }
        if let film = project {
            let two = try await stills(film, still, session)
            await pick([two[0]])
            try await push("Find & cover")
            _ = await until(30) { self.clipPanel.answer?.isBusy == false }
            check("No face found says what to do, in the words of the panel", clipPanel.answer?.text == "No face found. Use Box by hand." && clipPanel.answer?.failed == true, clipPanel.answer?.text ?? "none")
            _ = try await own("history.undo", [:])
            _ = await until { self.clip(self.project, ids[0]) != nil }
        }

        // An answer about a sound track, and then the main one; and one from another project.
        let tone = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-tone-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: tone) }
        try Self.toneWithAPause().write(to: tone)
        guard let heardFile = try await own("media.import", ["paths": .array([.string(tone.path)])])["added"]?.arrayValue?.first?["id"]?.stringValue else { return check("A sound file", false, "") }
        let sound: EntityID = "travel_sound"
        await perform([AddTrack(kind: .audio, id: "travel_tone"), AddClip(track: "travel_tone", asset: EntityID(heardFile), start: .zero, id: sound)], in: session)
        _ = await until { self.clip(self.project, sound) != nil }
        await pick([sound])
        try await push("Find pauses")
        let heard = await until(20) { self.clipPanel.answer?.isBusy == false }
        timeline.select([])
        _ = await until { self.lastPanelTarget != [sound] }
        check("An answer about a sound track goes when the panel is about the main one", heard && clipPanel.answer == nil, clipPanel.answer?.text ?? "")
        try await push("Find pauses")
        _ = await until(20) { self.clipPanel.answer?.isBusy == false }
        let stayed = clipPanel.answer != nil
        clipPanel.answer?.session = UUID()
        clipPanel.update(project: project, selection: lastPanelTarget)
        check("An answer of another project goes with it", stayed && clipPanel.answer == nil && clipPanel.answerLine.superview == nil, "")

        // The place in the panel: kept while a clip is changed, and a new one starts at its heading.
        await pick([ids[0]])
        guard let scroll = clipPanel.content.enclosingScrollView, let doc = scroll.documentView, doc.frame.height > scroll.contentView.bounds.height + 60 else { return }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 50))
        scroll.reflectScrolledClipView(scroll.contentView)
        _ = try await own("clip.setAudio", ["ids": .array([.string(ids[0].raw)]), "gainDB": .number(-3)])
        _ = await until { self.clip(self.project, ids[0])?.gainDB == -3 }
        await pause(0.2)
        let kept = scroll.contentView.bounds.minY
        await pick([ids[1]])
        await pause(0.1)
        check("The panel stays where it was scrolled to while its clip changes, and another clip starts at its heading", abs(kept - 50) < 1 && scroll.contentView.bounds.minY < 1, "\(kept), then \(scroll.contentView.bounds.minY)")
    }

    /// Two seconds, silent in the middle.
    private static func toneWithAPause() -> Data {
        let rate = 48000, step: Double = 2 * Double.pi * 330 / 48000
        let silent: Range<Int> = 24000..<72000
        var samples: [Int16] = []
        for i in 0..<96000 {
            let wave: Double = sin(Double(i) * step) * 9000
            samples.append(silent.contains(i) ? 0 : Int16(wave))
        }
        let bytes = UInt32(samples.count * 2)
        var d = Data()
        func put(_ s: String) { d.append(Data(s.utf8)) }
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        put("RIFF"); put(bytes + 36); put("WAVEfmt "); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16)); put("data"); put(bytes)
        for s in samples { put(s) }
        return d
    }

    // MARK: the accent

    private func testWhiteIsNoAccent(_ session: EditorSession, _ check: Check) async throws {
        go(to: .color, tab: "Accent")
        for (id, color) in [("travel_white", "#FFFFFF"), ("travel_red", "#E8553D")] {
            _ = try await own("layer.create", ["engine": .string("text"), "id": .string(id), "name": .string(id == "travel_red" ? "Red title" : "White title"), "values": .object(["text": .string("Travel"), "color": .string(color)])])
        }
        await perform([SetAccent(mode: "gradient", stops: ["#E8553D", "#FFFFFF"])], in: session)
        _ = await until { self.accentPanel.colorFields[1].hex.uppercased() == "#FFFFFF" && self.project?.accent?.mode == .gradient }
        func line() -> NSTextField? { accentPanel.allSubviews.compactMap { $0 as? NSTextField }.first { $0.stringValue.hasPrefix("Not in the film yet.") && !$0.isHiddenOrHasHiddenAncestor } }
        accentPanel.colorFields[0].hex = "#00AAFF"
        accentPanel.colorFields[0].onChange?("#00AAFF", true)
        let wears = project?.recolored(Accent(mode: .gradient, stops: ["#00AAFF", "#FFFFFF"])).map(\.name) ?? []
        let counted = await until { line()?.stringValue == "Not in the film yet. \(wears.count == 1 ? "1 layer" : "\(wears.count) layers") will change." }, tip = line()?.toolTip ?? ""
        check("The accent panel counts the layers that will change, and names them", counted && wears.contains("Red title") && !wears.contains("White title") && tip == wears.joined(separator: "\n"), "\(line()?.stringValue ?? "no line"), \(tip.replacingOccurrences(of: "\n", with: ", "))")
        accentPanel.colorFields[1].hex = "#22CC88"
        accentPanel.colorFields[1].onChange?("#22CC88", true)
        accentPanel.allSubviews.compactMap { $0 as? NSButton }.first { $0.title == "Use in film" }?.performClick(nil)
        func color(_ id: EntityID) -> String { project?.media.first { $0.id == id }?.layer?.params.first { $0.name == "color" }?.value.string?.uppercased() ?? "" }
        let used = await until { color("travel_red") == "#00AAFF" }
        check("A white title is no wearer of an accent with white in it", used && color("travel_white") == "#FFFFFF", "red \(color("travel_red")), white \(color("travel_white"))")
    }

    // MARK: the checks themselves

    private func testFaultIsPutBack(_ ids: [EntityID], _ session: EditorSession, _ check: Check) async throws {
        let before = await currentProject(), top = await session.undoRevision, at = timeline.playhead, folds = FoldingSection.settings?.current.openSections
        var stopped = false
        do {
            try await travelling(in: session) {
                await perform([RemoveClips(ids: ids)], in: session)
                FoldingSection.settings.map { s in try? s.update { $0.openSections["color.waveform"] = !($0.openSections["color.waveform"] ?? true) } }
                runtime.player.play()
                throw EditorError.invalid("a fault on purpose")
            }
        } catch { stopped = true }
        let after = await currentProject(), last = await session.undoRevision
        check("Checks that stop in the middle put the film, the playhead and the folding back, and undo no more than their own", stopped && after == before && last == top && !runtime.player.isPlaying
              && runtime.player.currentTime == at && FoldingSection.settings?.current.openSections == folds, "last step \(last ?? -1) of \(top ?? -1)")
    }
}
