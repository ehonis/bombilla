import AppKit
import EditorCore
import EditorKit

extension TimelineView {
    /// Finder has let go, but the length was still a guess. Freeze the drop
    /// point and keys so a later mouse move cannot change the proposed edit.
    struct PendingOverwrite {
        let files: Incoming
        let at: DropPoint
        let session: EditorSession
        var ready = false
    }

    func releaseDrop() -> Bool {
        guard let files = drop, let session = owner?.openSession, let plan, !plan.commands.isEmpty else {
            if let project, drop?.isGone(from: project) == true { owner?.show(Incoming.gone) }
            cancelDrop()
            return false
        }
        let at = dropPoint()
        drop = nil
        mouseInWindow = nil
        openLanes = []
        takeKeyboard()
        if at.way.mode == .overwrite, !files.unread.isEmpty {
            pendingOverwrite = PendingOverwrite(files: files, at: at, session: session)
            owner?.dragSettingsChanged(updating: false)
            owner?.start { [self] in
                await files.reading?.value
                guard pendingOverwrite?.files === files, let project else { return }
                guard let corrected = dropPlan(project, files, at), !corrected.commands.isEmpty else {
                    owner?.show(files.trouble(in: project) ?? "This drop no longer fits")
                    cancelOverwrite()
                    return
                }
                if corrected.losses != plan.losses {
                    showOverwrite(corrected)
                } else {
                    applyDrop(files, at, corrected, session)
                }
            }
        } else {
            applyDrop(files, at, plan, session)
        }
        return true
    }

    private static let changedDrop = "Drop canceled. Drop again to see what will be covered."

    private func showOverwrite(_ preview: Plan) {
        var corrected = preview
        pendingOverwrite?.ready = true
        corrected.hand = []
        show(corrected, glides: true)
        placeWaiting()
        needsDisplay = true
        findFilms()
    }

    /// Both the incoming clips and the material they replace must still match.
    /// An unrelated edit, such as a marker, belongs in the refreshed preview.
    private func matches(_ preview: Plan, before: Project, after: Project) -> Bool {
        guard Landing.losses(preview.clips, before, after) == preview.losses else { return false }
        return preview.project.copied(preview.clips) == after.copied(preview.clips)
    }

    func refreshOverwrite() {
        guard let pending = pendingOverwrite, pending.ready else { return }
        guard let project, let plan, let next = dropPlan(project, pending.files, pending.at),
              !next.commands.isEmpty, next.clips == plan.clips, matches(plan, before: project, after: next.project) else {
            return cancelOverwrite(explain: true)
        }
        showOverwrite(next)
    }

    func cancelOverwrite(explain: Bool = false) {
        guard let pendingOverwrite else { return }
        pendingOverwrite.files.reading?.cancel()
        self.pendingOverwrite = nil
        placeWaiting()
        endDrag()
        if explain { owner?.show(Self.changedDrop) }
    }

    func takeOverwriteKey(_ key: String) -> Bool {
        guard let pending = pendingOverwrite else { return false }
        if key == "escape" { cancelOverwrite(); return true }
        guard key == "return" else { return false }
        if pending.ready, let plan { applyDrop(pending.files, pending.at, plan, pending.session) }
        return true
    }

    private func applyDrop(_ files: Incoming, _ at: DropPoint, _ preview: Plan, _ session: EditorSession) {
        pendingOverwrite = nil
        placeWaiting()
        let count = dragCount
        show(preview.landed, glides: true)
        needsDisplay = true
        owner?.start { [self] in
            await files.reading?.value
            defer { if dragCount == count { endDrag() } }
            guard let owner else { return }
            let done = await owner.perform(in: session) { p in
                if files.isGone(from: p) { throw EditorError.invalid(Incoming.gone) }
                let commands = try files.commands(in: p) { try at.commands($0, unread: files.unread, in: p) }
                if at.way.mode == .overwrite {
                    guard let result = applied(commands, to: p), matches(preview, before: p, after: result.project) else {
                        throw EditorError.invalid(Self.changedDrop)
                    }
                }
                return commands
            }
            guard done, let project else { return }
            select(files.items.map(\.clip).filter { (try? project.locate(clip: $0)) != nil })
            if let trouble = files.trouble(in: project) { owner.show(trouble) }
        }
    }
}
