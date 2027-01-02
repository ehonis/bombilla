import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    func testImportFiles(_ url: URL, _ check: (String, Bool, String) -> Void) async throws {
        guard let before = project else { return }
        let card = footagePlace.card
        card.showProject()
        card.browser.search.stringValue = "No matches"
        card.browser.changed()
        if let session = openSession { await importToPool([url], in: session) }
        let picked = mediaPanel.selected
        check("Import files clears a filter and selects the new file without editing the cut",
              picked.count == 1 && picked.first?.path == url.path && project?.tracks == before.tracks, "\(picked.map(\.name))")
        if let asset = picked.first {
            let folder = url.deletingLastPathComponent()
            let away = folder.appendingPathComponent("Absent.mov")
            try FileManager.default.moveItem(at: url, to: away)
            mediaPanel.lookAgain()
            let offline = await until { self.mediaPanel.places[asset.id] == .missing }
            let form = sharePlace.form
            let clear = form.gone == 0
            if let session = openSession { await addAtPlayhead([asset], in: session) }
            check("the same missing file blocks export only in the cut", offline && clear && form.gone == 1 && !form.ready, "\(form.gone)")
            try FileManager.default.moveItem(at: away, to: url)
            _ = try await call("history.undo", [:])
        }
        if project != before { _ = try await call("history.undo", [:]) }
        _ = await until { self.project == before }
    }

    func testFileProblems(_ url: URL, _ check: (String, Bool, String) -> Void) async {
        guard let asset = mediaPanel.rows.first, let window, let session = openSession else { return }
        for (action, title) in [("Locate…", "Couldn’t use that file."), ("Try again", "Can’t reach")] {
            let task = Task {
                if action == "Locate…" { await locate(asset, at: url, in: session) }
                else { await checkMac(UUID().uuidString) }
            }
            let shown = await until { window.attachedSheet != nil }
            let views = window.attachedSheet?.contentView?.allSubviews ?? []
            let buttons = views.compactMap { $0 as? NSButton }
            let text = views.compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: " ")
            check("a failed \(action) offers a remedy and Details", shown && text.contains(title) && buttons.contains { $0.title == action } && buttons.contains { $0.title == "Details" }, text)
            if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .alertSecondButtonReturn) }
            if shown { await task.value }
        }
    }
}
