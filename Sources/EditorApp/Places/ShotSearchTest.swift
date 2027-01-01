import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    func testShotSearch(_ shot: EntityID, _ file: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        guard let before = project else { return }
        let link = footagePlace.link, grid = footagePlace.card.browser.grid
        func undo() async throws {
            _ = try await call("history.undo", [:])
            _ = await until { self.project == before }
        }
        link.find(shot)
        mediaPanel.select([file])
        go(to: .edit, tab: "Media")
        let library = mediaPanel.browser.grid
        library.revealPicked()
        comeForward()
        press(36, "\r", [])
        let cut = await until { self.project != before }
        check("Return in Edit still cuts during a shot search", cut && project?.plan == before.plan && project?.tracks != before.tracks && link.shot == shot, here.rawValue)
        if cut { try await undo() }

        go(to: .footage)
        // A selected file disappeared from the pool before Attach could read it.
        var gone = try before.asset(file)
        gone.id = "gone"
        grid.display([FootageItem(asset: gone)], reset: true)
        grid.picked = [gone.id]
        link.add.performClick(nil)
        let refused = await until { link.add.isEnabled }
        check("a refused attachment keeps the search open", refused && link.shot == shot && project == before, here.rawValue)
        footagePlace.card.showProject()
        mediaPanel.select([file])
        grid.revealPicked()
        if let tile = grid.tiles.values.first(where: { $0.item.id == file }) {
            let point = NSPoint(x: tile.picture.midX, y: tile.picture.midY)
            tile.mouseDown(with: mouse(.leftMouseDown, point, in: tile, clicks: 2))
            let busy = !link.add.isEnabled
            _ = grid.take("return")
            let attached = await until { self.here == .plan }
            check("a double-click attaches and a second Return while busy never cuts",
                  busy && attached && project?.tracks == before.tracks && project?.plan.last?.takes.count == 1 && link.shot == nil, here.rawValue)
            if project != before { try await undo() }
        } else { check("a selected file for a double-click", false, "") }

        link.find(shot)
        go(to: .edit)
        await perform([RemoveCards(ids: [shot])], in: openSession)
        check("removing the shot ends even a hidden search", link.shot == nil, "")
        try await undo()
        go(to: .plan, tab: "Board")
    }
}
