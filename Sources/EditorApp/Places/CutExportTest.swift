import EditorCore
import EditorKit

extension MainWindowController {
    func testCutExport(_ id: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        let form = sharePlace.form
        guard let p = project, let track = p.tracks.first(where: { $0.kind == .main }) else { return }
        let last = here
        go(to: .share, tab: "Export")
        defer { go(to: last) }
        await form.loadRecent()
        let jobs = JobCenter(), current = try p.renderDigest()
        let job = await jobs.start("export") { _ in
            .object(["projectId": .string(p.id.raw), "renderDigest": .string(current), "path": .string("Film.mov")])
        }
        let film = ShareExport(try await jobs.wait(job, timeout: 2))
        let fresh = film?.outdated(at: current) == false
        let before = (form.missing, form.gone)
        let cut = AddClip(track: track.id, asset: id, start: p.duration, sourceDuration: Time(seconds: 1))
        await perform([cut], in: openSession)
        check("a preview counts only once its clip is in this cut", form.missing == before.0 + 1 && form.gone == before.1, "\(form.missing)")
        let changed = try project?.renderDigest()
        check("an edit during export leaves the old film marked as changed", fresh && film?.outdated(at: changed) == true, "")
        form.draft = true
        _ = try await call("history.undo", [:])
        _ = await until { self.project == p }
        check("taking the offline clip out clears the preview draft", form.missing == 0 && !form.draft, "\(form.missing)")
        check("undoing the edit makes the export current again", form.renderDigest == current && film?.outdated(at: form.renderDigest) == false, "")
    }
}
