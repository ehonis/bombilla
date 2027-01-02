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

    // MARK: the menu of looks on a locked track

    func testRefusedChoice(_ ids: [EntityID], _ session: EditorSession, _ check: Check) async throws {
        guard let main = project?.tracks.first(where: { $0.kind == .main }), let worn = look(of: ids[0]) else { return check("A graded clip to lock", false, "") }
        var other = Look(id: "travel_other", name: "Other")
        other.exposure = -30
        await perform([PutLook(look: other), SetTrack(id: main.id, locked: true)], in: session)
        await pick([ids[0]])
        let menu = inspector.lookPopup
        _ = await until { self.project?.tracks.first { $0.id == main.id }?.locked == true && menu.itemTitles.contains("Other") && self.inspector.shownLook?.id == worn.id }
        let title = menu.titleOfSelectedItem, before = await currentProject()
        for (name, i) in [("None", 0), ("Another look", menu.indexOfItem(withTitle: "Other")), ("New empty look", menu.numberOfItems - 1)] {
            show("")
            choose(i, in: menu)
            let told = await until { self.toast.text.contains("is locked") }
            let back = await until(1) { menu.titleOfSelectedItem == title }
            let same = await currentProject() == before, value = slider("exposure", in: inspector)?.doubleValue
            check("\(name) refused on a locked track leaves the menu, the sliders and the look as they were, and says why", told && back && same && inspector.shownLook == worn && value == worn.exposure,
                  "“\(toast.text)”, menu \(menu.titleOfSelectedItem ?? "none") for \(title ?? "none"), look \(inspector.shownLook?.id.raw ?? "none"), exposure \(value ?? .nan)")
        }
        await perform([SetTrack(id: main.id, locked: false)], in: session)
        _ = await until { self.project?.tracks.first { $0.id == main.id }?.locked == false }
        choose(menu.numberOfItems - 1, in: menu)
        let fresh = await until { self.inspector.shownLook != nil && self.inspector.shownLook?.id != worn.id && self.look(of: ids[0])?.id == self.inspector.shownLook?.id }
        check("New empty look still makes a new one for a graded clip", fresh && inspector.shownLook?.exposure == 0 && project?.looks.contains { $0.id == worn.id } == true, inspector.shownLook?.id.raw ?? "none")
        _ = try await own("history.undo", [:])
        _ = await until { self.look(of: ids[0])?.id == worn.id }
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

    // MARK: causes

    func testKnownCauses(_ ids: [EntityID], _ session: EditorSession, _ check: Check) async throws {
        go(to: .edit, tab: "Clip")
        await pick([ids[0]])
        guard let film = project, let c = clip(film, ids[0]), let at = film.media.firstIndex(where: { $0.id == c.asset }), let main = film.tracks.firstIndex(where: { $0.kind == .main }) else { return }
        let panel = clipPanel, io = EditorError(.io, "disk full"), invalid = EditorError.invalid("minPause is above 0"), none = EditorError(.notFound, "none")
        /// What the panel would say with the film changed like this.
        func says(_ tool: String, _ e: EditorError, _ scope: ClipInspectorView.Scope, _ change: (inout Project) -> Void = { _ in }) -> String {
            var p = film
            change(&p)
            panel.update(project: p, selection: scope == .track ? [] : ids.prefix(1) + [])
            defer { panel.update(project: project, selection: lastPanelTarget) }
            return panel.trouble(tool, e, about: scope)
        }
        func lose(_ p: inout Project) { p.media[at].path = "/gone/\(UUID().uuidString).mov"; p.media[at].fingerprint = "gone" }
        // The film may have no sound of its own.
        func hear(_ p: inout Project) { p.media[at].info.audio = AudioInfo(sampleRate: 48000, channels: 2, codec: "aac") }
        let quiet = says("audio.findSilence", invalid, .track) { $0.tracks[main].clips = [] }, odd = says("audio.findSilence", invalid, .track, hear)
        check("No sound is named only when there is none", quiet.hasPrefix("There is no sound") && !odd.contains("no sound") && odd.hasSuffix("."), "\(quiet) | \(odd)")
        // A sound made in the film, like the sample's: on a track of its own, and no file to miss.
        func make(_ p: inout Project) {
            let info = MediaInfo(duration: Time(seconds: 1), video: nil, audio: AudioInfo(sampleRate: 48000, channels: 2, codec: "layer"))
            p.media.append(MediaAsset(id: "travel_tap", path: "", name: "Tap", fingerprint: "", info: info, kind: .layer))
            p.tracks[main].clips = [Clip(id: "travel_tap_clip", asset: "travel_tap", start: .zero, duration: Time(seconds: 1), sourceStart: .zero, sourceDuration: Time(seconds: 1))]
        }
        let drawn = says("audio.findSilence", invalid, .track, make)
        check("A sound made in the film is a sound, and has no file to miss", drawn == odd, drawn)
        let full = says("matte.generate", io, .clip) { $0.media[at].matte = .vision }, lost = says("matte.generate", io, .clip) { $0.media[at].matte = .vision; lose(&$0) }
        check("A file is named as the cause only when it is missing", !full.contains("file") && lost == ClipInspectorView.lostFile
              && !says("audio.loudness", io, .film, hear).contains("file") && says("audio.loudness", io, .film, { hear(&$0); lose(&$0) }).contains("missing")
              && !says("face.track", io, .clip).contains("file") && says("face.track", io, .clip, lose) == ClipInspectorView.lostFile, "\(full) | \(lost)")
        let masks = [none, invalid, io].map { e in says("matte.generate", e, .clip) { $0.media[at].matte = .imported } }
        func status(_ code: String) -> String { ClipInspectorView.matteWords(.object(["mattes": .array([.object(["problem": .string("x"), "problemCode": .string(code)])])])) }
        check("Masks that are missing, that do not fit and anything else are three answers", masks[0] == ClipInspectorView.noMasks && masks[1] == ClipInspectorView.otherMasks && masks[2] == full
              && [status("not_found"), status("invalid"), status("io")] == [ClipInspectorView.noMasks, ClipInspectorView.otherMasks, ClipInspectorView.unreadMatte], masks.joined(separator: " | "))
        try await testPageCheck(c, session, check)
    }

    /// The page's checker: not there, not found, and with something to read.
    private func testPageCheck(_ c: Clip, _ session: EditorSession, _ check: Check) async throws {
        let settings = runtime.editor.settings, was = settings.current.hyperframes.command, page: EntityID = "travel_page"
        defer { try? settings.update { $0.hyperframes.command = was } }
        let made = try await own("hf.create", ["name": .string("Travel page"), "duration": .number(1), "id": .string(page.raw)])
        // The page's own folder, which an undo leaves.
        defer { if let folder = made["folder"]?.stringValue, folder.hasPrefix(session.url.path) { try? FileManager.default.removeItem(atPath: folder) } }
        await perform([AddTrack(kind: .overlay, id: "travel_pages"), AddClip(track: "travel_pages", asset: page, start: c.start, sourceDuration: Time(seconds: 1), id: "travel_page_clip")], in: session)
        _ = await until { self.clip(self.project, "travel_page_clip") != nil }
        await pick(["travel_page_clip"])
        func press(_ title: String, with command: [String]) async throws -> String {
            try settings.update { $0.hyperframes.command = command }
            guard let b = await steady({ self.clipPanel.allSubviews.compactMap { $0 as? NSButton }.first { $0.title == title } }), openSession === session else { throw EditorError(.notFound, "No button \(title)") }
            b.performClick(nil)
            _ = await until(20) { self.clipPanel.answer?.isBusy == false }
            return clipPanel.answer?.text ?? "none"
        }
        let more = clipPanel.answerLine.more, popup = clipPanel.answerLine.popup
        let unset = [try await press("Check", with: []), try await press("Render", with: [])], unknown = try await press("Check", with: ["bombilla-no-such-program"])
        check("Without HyperFrames on this Mac the panel says so, and where to set it up", unset + [unknown] == Array(repeating: ClipInspectorView.noHyperFrames, count: 3), (unset + [unknown]).joined(separator: " | "))
        let words = try await press("Check", with: ["/bin/sh", "-c", "echo 'index.html: 2 errors'; exit 1", "sh"])
        clipPanel.window?.contentView?.layoutSubtreeIfNeeded()
        let there = more.window != nil && !more.isHiddenOrHasHiddenAncestor && clipPanel.content.arrangedSubviews.contains(clipPanel.answerLine), whole = more.bounds.width >= more.intrinsicContentSize.width - 0.5
        more.performClick(nil)
        let text = popup.window?.contentView?.allSubviews.compactMap { $0 as? NSTextView }.first?.string
        check("The answer about a page stands under its buttons", there, "")
        check("The page's problems can be read under Details", words.hasPrefix("The page has problems.") && there && whole && popup.isShown && text == "index.html: 2 errors", "“\(words)”, “\(text ?? "nothing")”")
        popup.close()
        _ = await until { !popup.isShown }
        try await testDetails(c, session, check) { try await press("Check", with: ["/bin/sh", "-c", "echo '\($0)'; exit 1", "sh"]) }
        _ = try await press("How far is it?", with: ["/bin/sh", "-c", "echo 1", "sh"])
        check("An answer with nothing more to read has no Details", more.isHidden, "")
    }

    /// Details is open only while its answer is the one in the panel.
    private func testDetails(_ c: Clip, _ session: EditorSession, _ check: Check, _ ask: (String) async throws -> String) async throws {
        let panel = clipPanel, line = panel.answerLine, more = line.more, popup = line.popup
        func read() -> String? { popup.isShown ? popup.window?.contentView?.allSubviews.compactMap { $0 as? NSTextView }.first?.string : nil }
        /// A click like the mouse's: it also goes to the popover, which closes at one outside it.
        func click() async { await Hands.click(more); await pause(0.35) }
        func onScreen(_ v: NSView) -> NSRect { v.window?.convertToScreen(v.convert(v.bounds, to: nil)) ?? .zero }
        func button() -> NSButton? { panel.allSubviews.compactMap { $0 as? NSButton }.first { $0.title == "Check" } }

        _ = try await ask("first")
        _ = await front(window)
        // Something above the line that the next building leaves out.
        let above = NSView()
        above.heightAnchor.constraint(equalToConstant: 60).isActive = true
        panel.content.insertArrangedSubview(above, at: 0)
        await click()
        let open = read(), beside = popup.window?.frame ?? .zero, free = beside.intersection(onScreen(line)).isEmpty && button().map { beside.intersection(onScreen($0)).isEmpty } == true
        check("Details opens beside the panel, and its sentence and buttons stay in view", open == "first" && free, "\(open ?? "closed"), \(beside) over \(onScreen(line))")
        check("Details says what it shows", more.accessibilityHelp()?.isEmpty == false, more.accessibilityHelp() ?? "none")

        // A key for the editor: the clip would be gone.
        let steps = await session.revision
        await Hands.press("delete")
        await pause(0.2)
        check("A key does nothing to the film behind Details", await session.revision == steps && read() == "first", read() ?? "closed")
        if await session.revision != steps { _ = try await own("history.undo", [:]); await pick(["travel_page_clip"]) }

        func apart() -> CGFloat { (popup.window?.frame.midY ?? 0) - onScreen(line).midY }
        let was = button(), before = onScreen(line).midY, distance = apart()
        try await EditContext.$current.withValue(EditContext(author: Author(kind: .agent, name: "self-test", id: "details-test"))) {
            _ = try await self.own("marker.add", ["time": .number(c.start.seconds), "name": .string("Cue")])
        }
        let built = await until { button() != nil && button() !== was }
        // Long enough for a popover that fades.
        let gone = await until(1) { !popup.isShown }
        check("An agent's edit leaves Details open", built && !gone && read() == "first", "built again \(built), \(read() ?? "closed")")
        let follows = await until(2) { abs(apart() - distance) < 2 }, moved = onScreen(line).midY - before
        check("When the edit moves the line, Details goes with it", popup.isShown && follows && moved > 50, "line \(moved), \(distance) → \(apart())")
        _ = try await own("history.undo", [:])

        if read() == nil { await click() }
        if let clip = panel.content.enclosingScrollView?.contentView, let from = popup.window?.frame.midY {
            // Room to scroll, whatever the window's height.
            let room = NSView()
            room.heightAnchor.constraint(equalToConstant: 2000).isActive = true
            panel.content.addArrangedSubview(room)
            defer { room.removeFromSuperview() }
            panel.layoutSubtreeIfNeeded()
            func isAt(_ y: CGFloat) -> Bool { abs((popup.window?.frame.midY ?? 0) - y) < 2 }
            clip.scroll(to: NSPoint(x: 0, y: 30))
            let went = await until(2) { isAt(from + 30) }, to = popup.window?.frame.midY ?? 0
            clip.scroll(to: .zero)
            let back = await until(2) { isAt(from) }
            check("Details stays beside its line when the panel is scrolled", went && back, "\(from) → \(to)")
        }

        if read() == nil { await click() }
        await click()
        let shut = await until { !popup.isShown }, again = await until(0.5) { popup.isShown }
        check("A click on Details while it is open closes it, and only that", shut && !again, "closed \(shut), open again \(again)")
        // Set before it opens: that alone builds the panel again.
        try runtime.editor.settings.update { $0.hyperframes.command = ["/bin/sh", "-c", "echo second; exit 1", "sh"] }
        await pause(0.3)
        await click()
        let old = read()
        button()?.performClick(nil)
        _ = await until(20) { panel.answer?.isBusy == false }
        // At once each time: a popover still fading counts as shown, and eats the next click.
        let between = popup.isShown
        await pause(0.25)
        await click()
        check("After a second Check one click opens the new text", old == "first" && !between && read() == "second", "\(old ?? "closed"), still open \(between), \(read() ?? "closed")")

        let second = read()
        await pick([c.id])
        check("Another clip closes Details", second == "second" && !popup.isShown, "")
        popup.close()
        await pick(["travel_page_clip"])
        _ = try await ask("third")
        await click()
        let third = read()
        go(to: .edit, tab: "Effects")
        check("Another tab closes Details", !popup.isShown && third == "third", third ?? "closed")
        popup.close()
        go(to: .edit, tab: "Clip")
        await pause(0.35)
    }

    // MARK: another project meanwhile

    /// Two copies of the film, which have the same ids: what is chosen in the first never goes into the second.
    func testInputStaysHome(_ ids: [EntityID], _ session: EditorSession, _ check: Check) async throws {
        let home = session.url, dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-input-\(UUID().uuidString)")
        guard openSession === session else { throw EditorError(.conflict, "Another project was opened, so the checks stopped") }
        let first = dir.appendingPathComponent("first.bombilla"), second = dir.appendingPathComponent("second.bombilla"), cube = dir.appendingPathComponent("camera.cube")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "LUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n0.9 0.9 0.9\n".write(to: cube, atomically: true, encoding: .utf8)
        func open(_ url: URL) async throws {
            _ = try await call("project.open", ["path": .string(url.path)])
            _ = await until { self.openSession?.url.standardizedFileURL == url.standardizedFileURL && self.clip(self.project, ids[0]) != nil }
        }
        let ask = inspector.cameraCube, place = (here, self.place.tab), at = timeline.playhead
        do {
            _ = try await call("project.close", [:])
            for copy in [first, second] { try FileManager.default.copyItem(at: home, to: copy) }
            try await open(first)
            go(to: .color, tab: "Grade")
            await pick([ids[0]])
            let before = await currentProject()
            var asked = false
            inspector.cameraCube = { try? await open(second); asked = true; return cube.path }
            show("")
            choose(2, in: inspector.inputPopup)
            _ = await until { asked && self.toast.text.hasPrefix("Another project is open now") }
            await pause(0.3)
            let other = await currentProject(), told = toast.text
            try await open(first)
            let own = await currentProject()
            check("A LUT for the camera chosen while another project opened changes neither", asked && other?.media == before?.media && own?.media == before?.media && told == "Another project is open now, so nothing was changed",
                  "other \(other?.media == before?.media), first \(own?.media == before?.media), “\(told)”")
            inspector.cameraCube = { cube.path }
            await pick([ids[0]])
            choose(2, in: inspector.inputPopup)
            let source = clip(project, ids[0])?.asset
            check("With its project open it goes in", await until { self.project?.media.first { $0.id == source }?.input?.kind == .lut }, toast.text)
        } catch { check("The input checks came to their end", false, "\(error)") }
        inspector.cameraCube = ask
        try await open(home)
        go(to: place.0, tab: place.1.isEmpty ? nil : place.1)
        _ = try await call("player.seek", ["time": .number(at.seconds)])
    }
}
