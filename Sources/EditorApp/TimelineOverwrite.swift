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
            cancelDrop()
            return false
        }
        let at = dropPoint()
        drop = nil
        mouseInWindow = nil
        openLanes = []
        if at.way.mode == .overwrite, !files.unread.isEmpty {
            pendingOverwrite = PendingOverwrite(files: files, at: at, session: session)
            owner?.dragSettingsChanged(updating: false)
            window?.makeFirstResponder(self)
            Task {
                await files.reading?.value
                guard pendingOverwrite?.files === files, let project else { return }
                guard var corrected = dropPlan(project, files, at), !corrected.commands.isEmpty else {
                    owner?.show(files.trouble(in: project) ?? "This drop no longer fits")
                    cancelOverwrite()
                    return
                }
                if corrected.losses != plan.losses {
                    pendingOverwrite?.ready = true
                    corrected.hand = []
                    corrected.note = "Return to apply · Escape to cancel   " + corrected.note
                    show(corrected, glides: true)
                    needsDisplay = true
                    findFilms()
                } else {
                    applyDrop(files, at, corrected, session)
                }
            }
        } else {
            applyDrop(files, at, plan, session)
        }
        return true
    }

    func cancelOverwrite() {
        guard let pendingOverwrite else { return }
        pendingOverwrite.files.reading?.cancel()
        self.pendingOverwrite = nil
        endDrag()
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
        let count = dragCount
        show(preview.landed, glides: true)
        needsDisplay = true
        Task {
            await files.reading?.value
            defer { if dragCount == count { endDrag() } }
            guard let owner else { return }
            let done = await owner.perform(in: session) { p in
                let commands = files.commands(in: p) { at.commands($0, unread: files.unread, in: p) }
                // Another edit between preview and commit must never increase the loss.
                if at.way.mode == .overwrite, let result = applied(commands, to: p),
                   Landing.losses(preview.clips, p, result.project) != preview.losses {
                    throw EditorError.invalid("The timeline changed. Drop again to see what will be covered.")
                }
                return commands
            }
            guard done, let project else { return }
            select(files.items.map(\.clip).filter { (try? project.locate(clip: $0)) != nil })
            if let trouble = files.trouble(in: project) { owner.show(trouble) }
        }
    }
}
