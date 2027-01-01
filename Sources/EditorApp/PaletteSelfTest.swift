import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    func testPalette(_ check: (String, Bool, String) -> Void) async throws {
        go(to: .edit)
        timeline.select([])
        let before = timeline.pixelsPerSecond, history = paletteHistory
        defer {
            palette?.dismiss()
            paletteHistory = history
            timeline.pixelsPerSecond = before
        }
        func find(_ word: String) async -> Bool {
            press(40, "k", .command)
            guard await until(3, { self.palette?.field.currentEditor() != nil }) else { return false }
            for c in word { press(c == " " ? 49 : 0, String(c), []) }
            return await until { self.palette?.field.stringValue == word }
        }
        let found = await find("zoom in")
        check("⌘K finds a menu command with its key", found && palette?.matches.first?.key == "⌘=", palette?.field.stringValue ?? "closed")
        press(36, "\r", [])
        check("Return runs the command", await until { self.palette == nil && self.timeline.pixelsPerSecond > before }, "")
        let rev = revision
        let refused = await find("duplicate")
        press(36, "\r", [])
        try await Task.sleep(for: .milliseconds(100))
        check("a refused command stays open with a reason", refused && palette?.matches.first?.why != nil && revision == rev, "")
        press(53, "\u{1b}", [])
        check("Escape closes the palette", await until { self.palette == nil }, "")
        let typed = await find("jkl")
        check("J K L stay text while typing", typed && !runtime.player.isPlaying, "")
    }

    func testWelcome(_ path: String, _ check: (String, Bool, String) -> Void) async throws {
        guard await until(3, { !self.welcome.isHidden }) else { return check("Welcome without a project", false, "") }
        for place in [PlaceName.share, .footage, .edit] {
            go(to: place)
            check("Welcome in " + place.title, !welcome.isHidden && welcome.new.window === window, "")
        }
        let file = URL(fileURLWithPath: path)
        let drag = FakeDrag([file], in: window)
        check("Welcome takes a Finder drop", draggingEntered(drag) == .copy && welcome.receiving, "")
        draggingExited(drag)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-start-\(UUID().uuidString).bombilla")
        defer { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        await startFilm(at: url, preset: "reel", in: .edit, files: [file], card: nil)
        check("starting from footage puts it on Main", project?.tracks.first?.clips.count == 1 && welcome.isHidden && here == .edit, "clips \(project?.tracks.first?.clips.count ?? -1), visible \(!welcome.isHidden), place \(here), \(toast.text)")
        try await runtime.editor.closeProject()
        _ = await until { self.project == nil }
    }
}
