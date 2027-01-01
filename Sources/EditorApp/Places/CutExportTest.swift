import EditorCore
import EditorKit

extension MainWindowController {
    func testCutExport(_ id: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        let form = sharePlace.form
        guard let p = project, let track = p.tracks.first(where: { $0.kind == .main }) else { return }
        let jobs = JobCenter(), current = revision
        let job = await jobs.start("export") { _ in
            .object(["projectId": .string(p.id.raw), "projectRevision": .number(Double(current)), "path": .string("Film.mov")])
        }
        let film = ShareExport(try await jobs.wait(job, timeout: 2))
        let fresh = film?.outdated(at: form.revision) == false
        let before = (form.missing, form.gone)
        let cut = AddClip(track: track.id, asset: id, start: p.duration, sourceDuration: Time(seconds: 1))
        await perform([cut], in: openSession)
        check("a preview counts only once its clip is in this cut", form.missing == before.0 + 1 && form.gone == before.1, "\(form.missing)")
        form.draft = true
        _ = try await call("history.undo", [:])
        _ = await until { self.project == p }
        check("taking the offline clip out clears the preview draft", form.missing == 0 && !form.draft, "\(form.missing)")
        check("an export keeps its revision across a change back to the same duration",
              fresh && project?.duration == p.duration && film?.outdated(at: form.revision) == true, "\(current) to \(form.revision)")
    }
}
