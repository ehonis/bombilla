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
