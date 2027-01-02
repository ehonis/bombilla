import AppKit
import EditorCore

extension MainWindowController {
    func testLayerPictures(_ text: EntityID, _ wipe: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        go(to: .footage)
        let card = footagePlace.card, grid = card.browser.grid
        card.showProject()
        card.browser.showAll()
        window?.contentView?.layoutSubtreeIfNeeded()
        let files = grid.items.prefix { $0.asset.layer == nil }
        check("Recorded shows files before layers and names both counts", !files.isEmpty && grid.items.dropFirst(files.count).allSatisfy { $0.asset.layer != nil } && card.projectSummary.contains("layers"), card.projectSummary)
        for (id, title) in [(text, "Text layer"), (wipe, "Graphic")] {
            grid.picked = [id]
            grid.revealPicked()
            let shown = await until { grid.tiles.values.contains { $0.item.id == id && $0.image != nil && $0.item.about == title } }
            check("Footage shows the picture of a \(title)", shown, "\(grid.items.map(\.about))")
        }
        go(to: .edit)
        try await testLayersAtOnce(text, wipe, check)
        try await testFilmsAtOnce(check)
    }

    /// A video that the library in Edit has shown is there from the first moment in Footage, where it never was.
    func testFilmsAtOnce(_ check: (String, Bool, String) -> Void) async throws {
        guard let before = await currentProject(), let old = before.media.first(where: { $0.layer == nil && $0.info.video != nil && !$0.isImage }) else { return check("a video to show", false, "") }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("New here \(UUID().uuidString).\((old.path as NSString).pathExtension)")
        try FileManager.default.copyItem(atPath: old.path, toPath: file.path)
        defer { try? FileManager.default.removeItem(at: file) }
        let small = mediaPanel.browser, large = footagePlace.card.browser
        go(to: .edit, tab: "Media")
        small.showAll()
        let added = try await call("media.import", ["paths": .array([.string(file.path)])])
        let id = EntityID(added["added"]?.arrayValue?.first?["id"]?.stringValue ?? "")
        func tile(_ b: FootageBrowser) -> FootageTile? { b.grid.tiles.values.first { $0.item.id == id } }
        _ = await until { small.grid.items.contains { $0.id == id } }
        small.grid.picked = [id]
        small.grid.revealPicked()
        let read = await until(10) { tile(small)?.image != nil }
        go(to: .footage)
        footagePlace.card.showProject()
        large.showAll()
        large.grid.picked = [id]
        large.grid.revealPicked()
        window?.contentView?.layoutSubtreeIfNeeded()
        // No waiting from here.
        let there = tile(large)?.image
        check("Footage shows a video from its first moment when Edit has its picture already", read && there != nil, "read in Edit \(read), tile \(tile(large) != nil), picture \(there != nil)")
        let film = project, shelf = large.grid.films.shelf, kept = shelf.count
        mediaPanel.update(project: nil)
        let left = shelf.count
        mediaPanel.update(project: film)
        check("no picture of a film stays when another one is opened", kept > 0 && left == 0 && mediaPanel.browser.grid.films.shelf === shelf, "\(kept), then \(left)")
        go(to: .edit)
        for _ in 0..<2 where await currentProject() != before { _ = try? await call("history.undo", [:]) }
        _ = await until { self.project == before }
    }
}
