import AppKit
import EditorCore
import EditorKit

/// A grade that was copied. It is the look itself, not a copy of its values:
/// clips of one scene then change together. "Change Only This Clip" is the way
/// out of that.
struct CopiedGrade {
    var project: EntityID
    /// Nil: the clip had none, and pasting it gives the original back.
    var look: Look?
}

extension Project {
    /// The look a clip shows with, its track's included.
    func wornLook(_ clip: EntityID) -> Look? {
        guard let (t, c) = try? locate(clip: clip), let id = tracks[t].clips[c].look ?? tracks[t].look else { return nil }
        return looks.first { $0.id == id }
    }

    /// Those of the clips that have a picture, in the order of the film.
    func withPicture(_ ids: [EntityID]) -> [EntityID] {
        let asked = Set(ids), seen = Set(media.filter { $0.info.video != nil }.map(\.id))
        return tracks.filter { $0.kind != .audio }.flatMap(\.clips).filter { asked.contains($0.id) && seen.contains($0.asset) }
            .sorted { $0.start < $1.start }.map(\.id)
    }

    /// Gives the clips a grade that was copied, also when its look was deleted since.
    func pasting(_ grade: CopiedGrade, on clips: [EntityID], newID: () -> String = { IDGenerator.newSeed() }) -> [any EditorCommand] {
        var wanted = grade.look
        if wanted == nil, clips.contains(where: { (try? locate(clip: $0)).map { tracks[$0.0].look != nil } ?? false }) {
            // Without a look of its own such a clip would take its track's.
            wanted = Look(id: EntityID("look_" + newID()), name: "Original")
        }
        guard var look = wanted else { return [AssignLook(look: nil, clips: clips)] }
        if looks.contains(where: { $0.id == look.id }) { return [AssignLook(look: look.id, clips: clips)] }
        look.id = EntityID("look_" + newID())
        for i in look.picked.indices { look.picked[i].id = EntityID("color_" + newID()) }
        return [PutLook(look: look), AssignLook(look: look.id, clips: clips)]
    }
}

extension MainWindowController {
    /// Copy Grade and Paste Grade, for the person and for an agent alike.
    func gradeTools() -> [Tool] {
        let w = AppBox(value: self)
        let ids = Parameter("ids", .array(.id), "Clip ids; default the selection, or the clip under the playhead")
        return [
            Tool("ui.copyGrade", .manage, "Copy the grade of a clip for ui.pasteGrade (⌥⌘C). Of several clips the first one's. A clip without a grade copies as the original.", [ids]) { _, args in
                let ids = try args.strings("ids")?.map { EntityID($0) }
                return try await MainActor.run {
                    let look = try w.value.copyGrade(ids)
                    return .object(["look": look.map { .string($0.id.raw) } ?? .null])
                }
            },
            Tool("ui.pasteGrade", .write, "Paste the copied grade on clips (⌥⌘V), as one undo step. They share the look from then on: a change to it shows in all of them, and look.duplicate gives one a look of its own.", [ids]) { _, args in
                try await w.value.pasteGrade(try args.strings("ids")?.map { EntityID($0) })
            },
        ]
    }

    /// The clips a grade is copied from or pasted on: what the Grade panel is for.
    private func gradeClips(_ given: [EntityID]?) throws -> (Project, [EntityID]) {
        guard let p = project else { throw EditorError.invalid("Open or create a project first") }
        let asked = given ?? inspectorTarget(), clips = p.withPicture(asked)
        guard !clips.isEmpty else { throw EditorError.invalid(asked.isEmpty ? "Select a clip first" : "Sound has no grade. Select a clip with a picture") }
        return (p, clips)
    }

    @discardableResult
    private func copyGrade(_ given: [EntityID]?) throws -> Look? {
        let (p, clips) = try gradeClips(given), look = p.wornLook(clips[0])
        copiedGrade = CopiedGrade(project: p.id, look: look)
        show(look.map { "Copied the grade “\($0.name)”" } ?? "Copied the original: this clip has no grade")
        return look
    }

    private func pasteGrade(_ given: [EntityID]?) async throws -> JSONValue {
        let (p, clips) = try gradeClips(given)
        guard let grade = copiedGrade else { throw EditorError.invalid("No grade was copied yet. Select a graded clip and choose Copy Grade") }
        guard grade.project == p.id else { throw EditorError.invalid("This grade is from another project. Save it as a look there, then pick it here") }
        guard let session = openSession else { throw EditorError.invalid("Open or create a project first") }
        try await edit(in: session) { $0.pasting(grade, on: clips) }
        let on = clips.count == 1 ? "1 clip" : "\(clips.count) clips"
        show(grade.look.map { "Pasted “\($0.name)” on \(on)" } ?? "Pasted the original on \(on)")
        return .object(["clips": .array(clips.map { .string($0.raw) }), "look": project?.wornLook(clips[0]).map { .string($0.id.raw) } ?? .null])
    }

    /// For the menus: whether there is something to copy, or to paste and where.
    func gradeWorks(paste: Bool) -> Bool {
        guard let p = project, !p.withPicture(inspectorTarget()).isEmpty else { return false }
        return !paste || copiedGrade?.project == p.id
    }

    /// From a key or a menu. Copied at once: the paste may be right behind it.
    func gradeBinding(_ tool: String) -> Bool {
        func say(_ error: Error) {
            show((error as? EditorError)?.message ?? "\(error)")
            NSSound.beep()
        }
        if tool == "ui.copyGrade" {
            do { try copyGrade(nil) } catch { say(error) }
            return true
        }
        guard tool == "ui.pasteGrade" else { return false }
        Task { do { _ = try await pasteGrade(nil) } catch { say(error) } }
        return true
    }

    /// The two in the menu of a clip, in Color's strip and on the timeline.
    func addGradeItems(to m: NSMenu) {
        // Nobody asks again while it is open.
        m.autoenablesItems = false
        for (title, tool) in [("Copy Grade", "ui.copyGrade"), ("Paste Grade", "ui.pasteGrade")] {
            let i = NSMenuItem(title: title, action: #selector(runGradeItem(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = tool
            i.isEnabled = gradeWorks(paste: tool == "ui.pasteGrade")
            m.addItem(i)
        }
    }

    @objc private func runGradeItem(_ i: NSMenuItem) {
        if let tool = i.representedObject as? String { runBinding(tool: tool, args: nil) }
    }
}
