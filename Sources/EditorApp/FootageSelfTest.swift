import AppKit
import EditorCore
import EditorKit

/// The self-test's part on footage: a card is read, its clip imported with a
/// preview, the card goes away and comes back. `movie` is used up.
extension MainWindowController {
    func testFootage(_ movie: URL, _ check: (String, Bool, String) -> Void) async throws {
        let fm = FileManager.default, top = fm.temporaryDirectory.appendingPathComponent("bombilla-uitest-card-\(UUID().uuidString)")
        let card = top.appendingPathComponent("CARD"), away = top.appendingPathComponent("AWAY")
        defer { try? fm.trashItem(at: top, resultingItemURL: nil) }
        try fm.createDirectory(at: card.appendingPathComponent("DCIM"), withIntermediateDirectories: true)
        try fm.moveItem(at: movie, to: card.appendingPathComponent("DCIM/CLIP_0001.MP4"))
        try Data("not a movie".utf8).write(to: card.appendingPathComponent("DCIM/CLIP_0002.MP4"))
        let w = FootageWindow(mainWindow: self)
        w.showWindow(nil)
        defer { w.close() }
        w.open(.init(title: "Card", path: card.path, symbol: "folder"))
        var ok = await until(10) { w.rows.count == 2 }
        check("the card window lists what is on a card and says what cannot be read", ok && w.rows.filter { $0.problem != nil }.count == 1 && w.ticked.count == 1, "\(w.rows)")
        w.importButton.performClick(nil)
        ok = await until(90) { w.rows.first { $0.problem == nil }?.inProject == true }
        let id = await currentProject()?.media.first { $0.path.hasSuffix("CLIP_0001.MP4") }?.id
        guard let id, let track = await currentProject()?.tracks.first(where: { $0.kind == .main })?.id else { return check("Import puts it in the media list", false, "\(ok)") }
        ok = await until { self.mediaPanel.selected.map(\.id) == [id] }
        check("Import puts it in the media list and selects it", ok, "\(mediaPanel.selected.map(\.name))")

        let end = await currentProject()?.duration.seconds ?? 0
        _ = try await call("clip.add", ["asset": .string(id.raw), "track": .string(track.raw), "start": .number(end), "sourceStart": .number(0), "sourceDuration": .number(1)])
        try fm.moveItem(at: card, to: away)
        await runtime.player.reopen()
        ok = await until { self.mediaPanel.places[id] == .preview }
        check("with the card out, the film plays from the preview", ok && runtime.player.lastError == nil && runtime.player.built != nil, "\(runtime.player.lastError ?? "") \(String(describing: mediaPanel.places[id]))")
        await findFootage(in: away)
        ok = await until { self.mediaPanel.places[id] == .here }
        let path = await currentProject()?.media.first { $0.id == id }?.path ?? ""
        check("Find Missing Files points the clip at its original", ok && path.contains("/AWAY/"), path)
        _ = try await call("history.undo", [:])
    }
}
