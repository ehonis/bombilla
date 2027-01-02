import AppKit
import EditorCore
import EditorKit

/// Color and the Clip panel keep to the film the person saw, like the timeline:
/// what was pressed just before another version opens changes nothing there.
/// Versions have clips of the same ids, and grades of their own.
extension MainWindowController {
    func testOtherVersion(_ ids: [EntityID], _ session: EditorSession, _ check: Check) async throws {
        guard ids.count > 2, let c = clip(project, ids[1]) else { return check("Three clips for another version", false, "") }
        let words = "Another version is open now, so nothing was changed"
        var day = Look(id: "travel_film", name: "Film")
        day.exposure = 20
        _ = try await own("layer.create", ["engine": .string("text"), "id": .string("travel_film_title"), "name": .string("Film title"), "values": .object(["text": .string("Travel"), "color": .string("#E8553D")])])
        // A title over the second shot, for what follows and what does not.
        let title: EntityID = "travel_film_clip", length = Time.min(c.duration, Time(seconds: 1))
        await perform([PutLook(look: day), AssignLook(look: day.id, clips: [ids[0], ids[2]]), SetAccent(mode: "solid", stops: ["#E8553D"]),
                       AddTrack(kind: .overlay, id: "travel_film_over"), AddClip(track: "travel_film_over", asset: "travel_film_title", start: c.start, sourceDuration: length, id: title)], in: session)
        _ = await until { self.clip(self.project, title) != nil && self.look(of: ids[0])?.id == day.id }
        guard let film = project else { return }
        func back() async throws {
            func isBack(_ p: Project?) -> Bool { p?.sameFilm(as: film) == true && p?.version == film.version }
            // Asked of the session: a window that is late would have one step too many undone.
            for _ in 0..<6 {
                if isBack(await currentProject()) { break }
                _ = try await own("history.undo", [:])
            }
            _ = await until { isBack(self.project) }
        }
        func ready(_ id: EntityID, _ place: PlaceName, _ tab: String) async {
            go(to: place, tab: tab)
            await pick([id])
            _ = await until { self.inspector.shownLook?.id == self.look(of: id)?.id }
        }
        func strip(_ id: EntityID) -> NSMenu? { colorPlace.strip.middle(of: id.raw).flatMap { colorPlace.strip.menu(for: mouse(.rightMouseDown, $0, in: colorPlace.strip)) } }
        func send(_ i: NSMenuItem?) { if let i { _ = i.target?.perform(i.action, with: i) } }
        func send(_ b: NSControl?) { if let b { _ = b.sendAction(b.action, to: b.target) } }

        await ready(ids[0], .color, "Grade")
        try await press("alt+cmd+c")
        check("A grade to paste in this film", await until { self.copiedGrade?.look?.id == day.id }, toast.text)
        typealias Act = () -> Void
        let answers = "A button that answers"
        let edits: [(String, () async -> Act?)] = [
            ("⌥⌘V", { await ready(ids[1], .color, "Grade"); return { _ = self.handleKey("alt+cmd+v") } }),
            ("Paste Grade in the strip's menu", {
                await ready(ids[1], .color, "Grade")
                return strip(ids[1])?.item(withTitle: "Paste Grade").map { i in { send(i) } }
            }),
            ("A look chosen in the menu", {
                await ready(ids[1], .color, "Grade")
                let menu = self.inspector.lookPopup, i = menu.itemArray.firstIndex { $0.representedObject as? String == day.id.raw }
                return i.map { i in { menu.selectItem(at: i); send(menu) } }
            }),
            ("Change Only This Clip", {
                await ready(ids[0], .color, "Grade")
                _ = await self.until { self.inspector.sharing.item(withTitle: "Change Only This Clip") != nil }
                return self.inspector.sharing.item(withTitle: "Change Only This Clip").map { i in { send(i) } }
            }),
            ("The camera's color", {
                await ready(ids[0], .color, "Grade")
                let menu = self.inspector.inputPopup
                return { menu.selectItem(at: 1); send(menu) }
            }),
            ("Use in film", {
                self.go(to: .color, tab: "Accent")
                await self.pause(0.2)
                let field = self.accentPanel.colorFields[0], b = self.accentPanel.allSubviews.compactMap { $0 as? NSButton }.first { $0.title == "Use in film" }
                field.hex = "#00AAFF"
                field.onChange?("#00AAFF", true)
                return b.map { b in { send(b) } }
            }),
            (answers, {
                await ready(ids[0], .edit, "Clip")
                return self.measure().map { name in { self.clipPanel.ask("clip.setAudio", ["ids": .array([.string(ids[0].raw)]), "gainDB": .number(-3)], from: name, "Working") { _ in "Done." } } }
            }),
        ]
        for (name, make) in edits {
            try await back()
            guard let act = await make() else { check("\(name), and another version opens", false, "not there"); continue }
            show("-")
            clipPanel.answer = nil
            let was = await session.revision
            act()
            meanwhile { _ = try? await session.apply([AddVersion(name: "Short")]) }
            // Where this one says it: under its button, or at the bottom.
            let said = await until { name == answers ? self.clipPanel.answer?.text == words : self.message?.0.contains(words) == true }
            _ = await until { self.project?.version != film.version }
            await pause(0.2)
            let now = await currentProject(), more = await session.revision - was
            check("\(name), and another version opens: it is left alone and says so", said && more == 1 && now?.sameFilm(as: film) == true, "\(more) steps, “\(message?.0 ?? "")”, “\(clipPanel.answer?.text ?? "")”")
        }
        try await back()

        // A menu stays for the film it was opened in, also when the window shows the other one by then.
        await ready(ids[1], .color, "Grade")
        let open = strip(ids[1]), copied = copiedGrade?.look?.id
        await perform([AddVersion(name: "Short")], in: session)
        _ = await until { self.project?.version != film.version }
        let n = await steps()
        show("-")
        send(open?.item(withTitle: "Paste Grade"))
        let paste = await until { self.message?.0.contains(words) == true }
        send(open?.item(withTitle: "Copy Grade"))
        let copy = message?.0 == "Another film is open now, so nothing was copied"
        await pause(0.2)
        let none = await steps() - n
        check("The grade menu stays with the film it was opened in", paste && copy && none == 0 && copiedGrade?.look?.id == copied && look(of: ids[1]) == nil, "\(none) steps, paste \(paste), copy \(copy)")
        try await back()

        // What a key says goes along, and nothing in the film moves.
        await ready(ids[0], .color, "Grade")
        runBinding(tool: "ui.pasteGrade", args: .object(["ids": .array([.string(ids[1].raw)])]))
        let there = await until { self.look(of: ids[1])?.id == day.id }
        func starts(_ p: Project?) -> [Time] { p?.tracks.flatMap { $0.clips.map(\.start) } ?? [] }
        check("A key that names clips pastes the grade on those, and no title moves", there && starts(project) == starts(film), toast.text)
        try await back()
        runBinding(tool: "ui.copyGrade", args: .object(["ids": .array([.string(ids[1].raw)])]))
        check("A key that names a clip copies its grade", copiedGrade != nil && copiedGrade?.look == nil, toast.text)

        // By hand like on the timeline: a title goes with its shot when a button of the panel cuts before it.
        await ready(ids[0], .edit, "Clip")
        let follows = timelineSettings.follow
        defer { try? runtime.editor.settings.update { $0.timeline.follow = follows } }
        try runtime.editor.settings.update { $0.timeline.follow = true }
        guard let name = measure() else { return check("A button that answers", false, "") }
        clipPanel.ask("clip.remove", ["ids": .array([.string(ids[0].raw)])], from: name, about: .film, "Cutting") { _ in "Done." }
        _ = await until { self.clip(self.project, ids[0]) == nil }
        let shot = clip(project, ids[1])?.start, over = clip(project, title)?.start
        check("What a button of the Clip panel cuts takes the titles along", shot != nil && shot != c.start && over == shot, "shot \(shot?.seconds ?? -1), title \(over?.seconds ?? -1)")
        try await back()

        // What goes wrong for a reason of its own says that one, also with another version open by then.
        let still = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-still-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: still) }
        await pick([try await stills(film, still, session)[0]])
        let find = await steady { self.clipPanel.allSubviews.compactMap { $0 as? NSButton }.first { $0.title == "Find & cover" } }
        clipPanel.answer = nil
        send(find)
        meanwhile { _ = try? await session.apply([AddVersion(name: "Short")]) }
        _ = await until(30) { self.clipPanel.answer?.isBusy == false }
        let other = await currentProject()?.version != film.version
        check("With another version open, a button that fails for its own reason says that one", other && clipPanel.answer?.text == "No face found. Use Box by hand.", clipPanel.answer?.text ?? "none")
        try await back()
    }

    /// The name of a button the panel always has.
    private func measure() -> String? {
        clipPanel.allSubviews.compactMap { $0 as? NSButton }.first { $0.title == "Measure" }?.identifier?.rawValue
    }
}
