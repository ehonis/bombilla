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
    /// Gives the clips a grade that was copied, also when its look was deleted
    /// since. Nothing when they have it all: that is no step to undo.
    func pasting(_ grade: CopiedGrade, on clips: [EntityID], package: URL) throws -> [any EditorCommand] {
        if clips.allSatisfy({ wornLook($0)?.id == grade.look?.id }) { return [] }
        // The table of a look is a file in the project. Tables read once stay in
        // memory, so without it the film looks right until the next start.
        if let lut = (looks.first { $0.id == grade.look?.id } ?? grade.look)?.lut, (try? ProjectFiles(package: package).read(lut.file)) == nil {
            throw EditorError(.io, "The LUT “\(lut.name)” of this grade is missing from the project, so nothing was pasted. Load its .cube file again under Curves, then copy the grade again")
        }
        var wanted = grade.look
        if wanted == nil, clips.contains(where: { (try? locate(clip: $0)).map { tracks[$0.0].look != nil } ?? false }) {
            // Without a look of its own such a clip would take its track's.
            wanted = Look(id: .random("look"), name: "Original")
        }
        guard var look = wanted else { return [AssignLook(look: nil, clips: clips)] }
        if looks.contains(where: { $0.id == look.id }) { return [AssignLook(look: look.id, clips: clips)] }
        look.id = .random("look")
        for i in look.picked.indices { look.picked[i].id = .random("color") }
        return [PutLook(look: look), AssignLook(look: look.id, clips: clips)]
    }
}

extension MainWindowController {
    /// Copy Grade and Paste Grade, for the person and for an agent alike.
    func gradeTools() -> [Tool] {
        let w = AppBox(value: self)
        let ids = Parameter("ids", .array(.id), "Clip ids; default the selection, or the clip under the playhead")
        return [
            Tool("ui.copyGrade", .manage, "Copy the grade of a clip for ui.pasteGrade (⌥⌘C). Of several clips the one under the playhead, else the first in the film. A clip without a grade copies as the original.", [ids]) { _, args in
                let ids = try args.strings("ids")?.map { EntityID($0) }
                return try await MainActor.run {
                    let look = try w.value.copyGrade(ids)
                    return .object(["look": look.map { .string($0.id.raw) } ?? .null])
                }
            },
            Tool("ui.pasteGrade", .write, "Paste the copied grade on clips (⌥⌘V), as one undo step; on a locked track nothing changes. They share the look from then on: a change to it shows in all of them, and look.duplicate gives one a look of its own.", [ids]) { _, args in
                try await w.value.pasteGrade(try args.strings("ids")?.map { EntityID($0) })
            },
        ]
    }

    /// The clips a grade is copied from or pasted on, the active one first: what
    /// the Grade panel is for.
    private func gradeClips(_ given: [EntityID]?) throws -> (Project, [EntityID]) {
        guard let p = project else { throw EditorError.invalid("Open or create a project first") }
        let asked = given.map { p.activeFirst(Set($0), at: timeline.playhead) } ?? inspectorTarget(), clips = p.withPicture(asked)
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
        // Said first: the clips are not there in another film.
        try openSession?.checkFilm(project)
        let (p, clips) = try gradeClips(given)
        guard let grade = copiedGrade else { throw EditorError.invalid("No grade was copied yet. Select a graded clip and choose Copy Grade") }
        guard grade.project == p.id else { throw EditorError.invalid("This grade is from another project. Save it as a look there, then pick it here") }
        guard let session = openSession else { throw EditorError.invalid("Open or create a project first") }
        var changed = false
        try await edit(in: session) { now in
            let steps = try now.pasting(grade, on: clips, package: session.url)
            changed = !steps.isEmpty
            return steps
        }
        let look = project?.wornLook(clips[0])
        show(pasted(grade, look, on: clips, changed: changed))
        return .object(["clips": .array(clips.map { .string($0.raw) }), "look": look.map { .string($0.id.raw) } ?? .null, "changed": .bool(changed)])
    }

    /// What came of it. The clips share the look, which is not what "paste" says,
    /// so the words do. The look may have another name by now than when it was copied.
    private func pasted(_ grade: CopiedGrade, _ look: Look?, on clips: [EntityID], changed: Bool) -> String {
        let one = clips.count == 1, on = one ? "1 clip" : "\(clips.count) clips"
        guard changed else { return one ? "This clip has that grade already" : "These clips have that grade already" }
        guard grade.look != nil, let look, let p = project else { return "Pasted the original on \(on)" }
        let all = InspectorView.users(of: look.id, in: p).count
        return "Pasted “\(look.name)” on \(on)." + (all > clips.count ? " \(all) clips share it now" : one ? "" : " They share it now")
    }

    /// Why there is nothing to copy, or nothing to paste, for the menus; nil when there is.
    func gradeProblem(paste: Bool) -> String? {
        guard let p = project else { return "Open or create a project first" }
        let clips = p.withPicture(inspectorTarget())
        if clips.isEmpty { return "Select a clip with a picture first" }
        guard paste else { return nil }
        guard let copiedGrade else { return "No grade was copied yet" }
        if copiedGrade.project != p.id { return "The grade that was copied is from another project" }
        return p.lockedTrack(of: clips).map { "\($0) is locked. Unlock it first" }
    }

    /// From a key or a menu, for the film the person saw and the clips that were
    /// picked then, or the ones the key names. Copied at once: the paste may be right behind it.
    func gradeBinding(_ tool: String, _ args: JSONValue, for seen: EditContext.Film? = nil) -> Bool {
        func say(_ error: Error) {
            show(EditorError.words(of: error))
            NSSound.beep()
        }
        let ids = args["ids"]?.arrayValue?.compactMap { $0.stringValue.map { EntityID($0) } } ?? inspectorTarget()
        if tool == "ui.copyGrade" {
            do {
                // A menu can be open while the film changes under it.
                guard seen == nil || seen == film else { throw EditorError.invalid("Another film is open now, so nothing was copied") }
                try copyGrade(ids)
            } catch { say(error) }
            return true
        }
        start(for: seen) { [self] in
            do { _ = try await pasteGrade(ids) } catch { say(error) }
        }
        return true
    }

    /// The two in the menu of a clip, in Color's strip and on the timeline.
    func addGradeItems(to m: NSMenu) {
        // Nobody asks again while it is open.
        m.autoenablesItems = false
        // What the menu was opened for, whatever is open or selected when one is chosen.
        let seen = film, clips = JSONValue.object(["ids": .array(inspectorTarget().map { .string($0.raw) })])
        for (title, tool) in [("Copy Grade", "ui.copyGrade"), ("Paste Grade", "ui.pasteGrade")] {
            let i = ShotAction(title) { [weak self] in _ = self?.gradeBinding(tool, clips, for: seen) }
            i.toolTip = gradeProblem(paste: tool == "ui.pasteGrade")
            i.isEnabled = i.toolTip == nil
            m.addItem(i)
        }
    }
}
