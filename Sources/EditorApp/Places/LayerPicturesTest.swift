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
    }
}
