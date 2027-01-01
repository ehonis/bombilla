import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    func testFootageFocus(_ file: EntityID, _ check: (String, Bool, String) -> Void) async {
        guard let window else { return }
        let grid = footagePlace.card.browser.grid
        func ask() async {
            let agent = EditContext(author: Author(kind: .agent, id: "self-test"))
            _ = try? await EditContext.$current.withValue(agent) {
                try await self.call("ui.place", ["place": .string("footage")])
            }
        }
        go(to: .edit, tab: "Media")
        mediaPanel.select([])
        await ask()
        check("Footage leaves the keyboard alone without a selection", here == .footage && window.firstResponder !== grid, "")
        mediaPanel.select([file])
        go(to: .edit, tab: "Media")
        _ = await front(window)
        let field = mediaPanel.browser.search
        field.selectText(nil)
        await ask()
        check("an agent opening Footage leaves the search field in use", here == .edit && field.currentEditor() != nil, here.rawValue)
        window.makeFirstResponder(nil)
        go(to: .edit)
        topRow.search.performClick(nil)
        let open = await until { self.palette?.ready == true }
        await ask()
        check("an agent opening Footage leaves the palette in use", open && palette != nil && here == .edit, here.rawValue)
        palette?.dismiss()
        go(to: .edit)
        let sheet = NSPanel()
        window.beginSheet(sheet, completionHandler: nil)
        await ask()
        check("an agent opening Footage leaves a sheet in place", window.attachedSheet === sheet && here == .edit, here.rawValue)
        window.endSheet(sheet)
        _ = await until { window.attachedSheet == nil }
        go(to: .plan, tab: "Board")
    }
}
