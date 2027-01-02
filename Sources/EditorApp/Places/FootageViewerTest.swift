import AppKit
import EditorCore
import EditorKit

/// A take is watched, marked and added in Footage, with the keys a person uses for it.
extension MainWindowController {
    func testFootageViewer(_ id: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        guard let before = project, let file = try? before.asset(id) else { return }
        let card = footagePlace.card, grid = card.browser.grid, viewer = card.viewer
        go(to: .footage)
        card.showProject()
        mediaPanel.select([id])
        grid.revealPicked()
        comeForward()
        let head = timeline.playhead
        func edge(_ key: UInt16, _ text: String) { press(key, text, []) }
        edge(49, " ")
        let plays = await until { viewer.isOpen && viewer.isPlaying && viewer.seconds > 0.1 }
        check("Space plays the selected file in Footage, with its sound", plays && here == .footage && viewer.player?.isMuted == false && viewer.player?.volume == 1
              && !card.side.isHidden && grid.isHiddenOrHasHiddenAncestor, "\(viewer.seconds)")
        let share = viewer.screen.frame.height / (window?.contentView?.bounds.height ?? 1)
        check("the picture is large and drawn", await until { viewer.screen.hasFrame } && share > 0.6, "\(share)")
        press(49, " ", [], again: true)
        let held = viewer.isPlaying
        edge(49, " ")
        check("Space pauses, and holding it does no more than one press", await until { !viewer.isPlaying } && held, "")
        func still() async { _ = await until { !viewer.isPlaying }; await pause(0.15) }
        let rate = file.info.video?.frameRate ?? 30
        await still()
        edge(115, "\u{f729}")
        _ = await until { viewer.seconds == 0 }
        for _ in 0..<5 { edge(124, "\u{f703}") }
        edge(123, "\u{f702}")
        check("the arrows step one frame", await until { abs(viewer.seconds - 4 / rate) < 0.002 }, "\(viewer.seconds)")
        edge(34, "i")
        let from = await until { self.project?.media.first { $0.id == id }?.marks?.start.seconds ?? 0 > 0 }
        edge(37, "l")
        let on = await until { viewer.isPlaying && viewer.seconds > 0.6 }
        edge(37, "l")
        let faster = await until { viewer.player?.rate == 2 }
        edge(38, "j")
        let back = await until { viewer.player?.rate == -1 }
        edge(40, "k")
        await still()
        edge(31, "o")
        let marked = await until { (self.project?.media.first { $0.id == id }?.marks?.duration.seconds ?? 99) < 30 }
        let marks = project?.media.first { $0.id == id }?.marks
        check("J K L play, and I and O mark where the viewer is", from && on && faster && back && marked && abs((marks?.end.seconds ?? 0) - viewer.seconds) < 0.05, "\(String(describing: marks)) at \(viewer.seconds)")
        check("the film's own playhead stays", timeline.playhead == head && !runtime.player.isPlaying, "\(timeline.playhead.seconds)")
        edge(53, "\u{1b}")
        check("Esc closes the viewer and keeps the selection and the keyboard", await until { !viewer.isOpen } && grid.picked == [id] && window?.firstResponder === grid
              && !grid.isHiddenOrHasHiddenAncestor && viewer.player == nil, "")
        edge(49, " ")
        _ = await until { viewer.isPlaying }
        check("a marked file opens at its range", viewer.seconds >= (marks?.start.seconds ?? 99) - 0.05 && viewer.seconds < (marks?.start.seconds ?? 0) + 1.5, "\(viewer.seconds)")
        edge(36, "\r")
        let added = await until { self.here == .edit && self.project?.tracks != before.tracks }
        let clip = timeline.selection.first.flatMap { self.clip(project, $0) }
        check("Return in the viewer adds the marked range and closes it", added && clip?.asset == id && clip?.sourceStart == marks?.start && clip?.sourceEnd == marks?.end && !viewer.isOpen,
              "\(String(describing: clip?.sourceStart.seconds))")
        for _ in 0..<6 where project != before { _ = try await call("history.undo", [:]); _ = await until(1) { self.project == before } }
        try await testAddToCut(file, check)
        timeline.go(to: head)
    }

    /// The button in the footer does what Return does, and the footer says what that is.
    private func testAddToCut(_ file: MediaAsset, _ check: (String, Bool, String) -> Void) async throws {
        guard let before = project else { return }
        let card = footagePlace.card, grid = card.browser.grid
        let lost = ["Summit.mov", "Ridge.mov", "Here.mov"].map { name in
            var a = file
            (a.id, a.name, a.marks) = (.random("media"), name, nil)
            if name != "Here.mov" { (a.path, a.fingerprint) = ("/nowhere/" + name, name) }
            return a
        }
        await perform([AddMedia(assets: lost)], in: openSession)
        _ = await until { self.mediaPanel.places[lost[1].id] == .missing }
        go(to: .footage)
        card.showProject()
        mediaPanel.select([])
        check("with nothing selected there is no button to add", card.toCut.isHidden && card.note.stringValue.contains("Space plays"), card.note.stringValue)
        mediaPanel.select([file.id])
        check("the footer's button adds one file", !card.toCut.isHidden && card.toCut.title == "Add to cut" && card.toCut.toolTip == "Return"
              && card.toCut.intrinsicContentSize.height == 28, card.toCut.title)
        mediaPanel.select([file.id, lost[0].id, lost[2].id])
        check("with one of three missing the footer and the button count two", card.toCut.title == "Add 2 to cut" && card.note.stringValue.hasPrefix("Return adds 2 · 1 missing"), card.note.stringValue)
        // An agent names the one to play first, wherever the grid has it.
        let order = grid.items.map(\.id).filter { [file.id, lost[2].id].contains($0) }
        _ = try await call("ui.footage", ["media": .array(order.reversed().map { .string($0.raw) }), "play": .bool(true)])
        check("playing several files starts with the first that was named", order.count == 2 && card.viewer.item?.id == order.last && grid.picked == Set(order), card.viewer.item?.name ?? "")
        _ = await until { card.viewer.isPlaying }
        window?.contentView?.layoutSubtreeIfNeeded()
        comeForward()
        await Hands.click(card.viewer.play)
        let paused = await until { !card.viewer.isPlaying }
        press(49, " ", [])
        check("after a click on Pause the keys still work", await until { card.viewer.isPlaying } && paused, "")
        press(53, "\u{1b}", [])
        check("and Esc gives the keyboard back to the files", await until { !card.viewer.isOpen } && window?.firstResponder === grid, "")
        press(49, " ", [])
        _ = await until { card.viewer.isOpen }
        let shown = card.viewer.item?.id
        window?.makeFirstResponder(rail)
        press(125, "\u{f701}", [.numericPad, .function])
        check("with the keyboard on the rail the arrows go to the next place", await until { self.here == .edit } && shown != nil, here.rawValue)
        go(to: .footage)
        mediaPanel.select([file.id, lost[0].id, lost[2].id])
        window?.contentView?.layoutSubtreeIfNeeded()
        comeForward()
        await Hands.click(card.toCut)
        let added = await until { self.here == .edit && self.timeline.selection.count == 2 }
        check("the button adds what is there, and nothing that is missing", added && timeline.selection.allSatisfy { clip(project, $0)?.asset != lost[0].id }, "\(timeline.selection.count)")
        if added { _ = try await call("history.undo", [:]) }
        go(to: .footage)
        mediaPanel.select([lost[0].id])
        check("a missing file is named with what Return does", card.note.stringValue == "Summit.mov is missing · Return locates it" && card.toCut.title == "Locate…", card.note.stringValue)
        grid.revealPicked()
        comeForward()
        press(36, "\r", [])
        let asked = await until { self.window?.attachedSheet != nil }
        if let sheet = window?.attachedSheet { window?.endSheet(sheet, returnCode: .cancel) }
        check("Return asks where the missing file is", await until { self.window?.attachedSheet == nil } && asked && here == .footage, here.rawValue)

        // Cells are as wide as their pictures, and ⇧ with an arrow extends from the first file.
        window?.contentView?.layoutSubtreeIfNeeded()
        let tiles = grid.tiles.sorted { $0.key < $1.key }.map(\.value)
        check("a cell is as wide as its picture with little room", !tiles.isEmpty && tiles.allSatisfy { abs($0.frame.width - max(124, $0.picture.width + 16)) < 1.5 }, "\(tiles.map { [$0.frame.width, $0.picture.width] })")
        if grid.items.count > 3 {
            comeForward()
            grid.pick(grid.items[1], flags: [])
            press(124, "\u{f703}", [.shift])
            press(124, "\u{f703}", [.shift])
            let three = await until { grid.picked == Set(grid.items[1...3].map(\.id)) }
            press(123, "\u{f702}", [.shift])
            let two = await until { grid.picked == Set(grid.items[1...2].map(\.id)) }
            press(124, "\u{f703}", [])
            check("⇧ and the arrows extend from the first file and come back", await until { grid.picked == [grid.items[3].id] } && three && two, "\(grid.picked.count)")
        }
        for _ in 0..<4 where project != before { _ = try await call("history.undo", [:]); _ = await until(1) { self.project == before } }
    }

    /// On a card Space checks files, so a double-click plays.
    func testCardViewer(_ check: (String, Bool, String) -> Void) async {
        let card = footagePlace.card, grid = card.browser.grid, viewer = card.viewer, ticked = card.ticked
        guard let tile = grid.tiles.values.first(where: { $0.item.source?.problem == nil && $0.item.source?.inProject == false }) else { return check("a file on the card to play", false, "") }
        let path = tile.item.asset.path, at = NSPoint(x: tile.picture.midX, y: tile.picture.midY)
        for n in 1...2 { tile.mouseDown(with: mouse(.leftMouseDown, at, in: tile, clicks: n)); tile.mouseUp(with: mouse(.leftMouseUp, at, in: tile, clicks: n)) }
        let plays = await until { viewer.isPlaying && viewer.item?.asset.path == path }
        check("a double-click plays a file on a card, from under the pointer", plays && viewer.seconds > 0.5 && card.ticked == ticked && card.note.stringValue.contains("Esc closes"), card.note.stringValue)
        press(36, "\r", [])
        let other = await until { card.ticked.contains(path) != ticked.contains(path) }
        press(36, "\r", [])
        check("Return in the viewer checks the file for import", await until { card.ticked == ticked } && other, "\(card.ticked.count)")
        press(53, "\u{1b}", [])
        _ = await until { !viewer.isOpen }
        press(37, "l", [])
        check("L plays the selected file on a card", await until { viewer.isPlaying }, "")
        // A disk can only be ejected once nothing on it is open.
        guard let disk = card.place else { return }
        Disks.leaving(disk.path)
        card.letGo()
        check("ejecting a card closes the file that plays from it", !viewer.isOpen && viewer.player == nil, "")
        Disks.stayed(disk.path)
        card.open(disk)
        _ = await until(10) { card.rows.count == 3 }
        card.tickAll()
    }

    /// Files checked on a card go to the shot they were imported for, and to no other.
    func testImportForShot(_ name: String, _ target: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        let card = footagePlace.card, link = footagePlace.link, previews = card.withPreviews.state
        guard let before = project, let disk = card.place, let path = card.rows.first(where: { $0.name == name })?.path else { return check("a file to import for a shot", false, "") }
        defer { card.withPreviews.state = previews }
        let other = EntityID.random("card")
        func takes(_ id: EntityID) -> Int { project?.plan.first { $0.id == id }?.takes.count ?? -1 }
        func back() async throws {
            for _ in 0..<4 where project != before { _ = try await call("history.undo", [:]); _ = await until(1) { self.project == before } }
        }
        func start() async -> Bool {
            link.find(target)
            card.open(disk)
            _ = await until(10) { card.rows.count == 3 }
            card.withPreviews.state = .off
            guard let item = card.browser.grid.items.first(where: { $0.asset.path == path }) else { return false }
            card.tickNone()
            card.tick(only: item, true)
            guard card.importButton.isEnabled else { return false }
            card.importButton.performClick(nil)
            return card.busy
        }
        var ran = await start()
        let attached = await until(20) { takes(target) == 1 && self.here == .plan }
        check("Import and attach gives the file to its shot and goes back to it", ran && attached && planPanel.open == target, "\(ran), \(takes(target)) takes, \(here.rawValue)")
        _ = await until { !card.busy }
        try await back()
        await perform([AddCard(what: "Another shot", id: other)], in: openSession)
        ran = await start()
        link.cancel.performClick(nil)
        link.find(other)
        let done = await until(20) { !card.busy }
        let came = project?.media.contains { $0.path.hasSuffix(name) } == true
        check("an import for a shot that was let go attaches to no other", ran && done && came && takes(target) == 0 && takes(other) == 0, "\(ran), \(came), \(takes(target)) and \(takes(other)) takes")
        try await back()
        link.find(target)
        card.open(disk)
        _ = await until(10) { card.rows.count == 3 }
    }

    #if DEBUG
    /// `ui.shotsTest`: the self-test's parts on Plan and Footage alone, on the open project.
    func shotsTool() -> Tool {
        let w = AppBox(value: self)
        return Tool("ui.shotsTest", .manage, "Run the parts of ui.selfTest about Plan and Footage alone, on the open project. Its main track needs a clip, and its plan must be empty.", [
            Parameter("media", .string, "A video with sound of 34 s or more"),
            Parameter("asset", .string, "The same video in the project"),
            Parameter("find", .string, "Only look for footage for this card, to take a picture of it"),
            Parameter("part", .oneOf(["shots", "meanwhile", "plan", "footage"]), "Which one; all without it"),
        ]) { _, args in
            if let card = try args.string("find") {
                await MainActor.run { w.value.footagePlace.link.find(EntityID(card)) }
                return .object(["finds": .string(card)])
            }
            let path = try args.requiredString("media"), asset = EntityID(try args.requiredString("asset")), part = try args.string("part")
            return try await EditContext.$current.withValue(EditContext(author: .person)) { try await w.value.shotChecks(path, asset, part) }
        }
    }

    private func shotChecks(_ path: String, _ asset: EntityID, _ part: String?) async throws -> JSONValue {
        var out: [JSONValue] = []
        func check(_ name: String, _ ok: Bool, _ note: String) { out.append(.string((ok ? "ok    " : "FAIL  ") + name + (ok || note.isEmpty ? "" : ": " + note))) }
        runtime.keymap.lend(.capcut)
        defer { runtime.keymap.lend(nil) }
        if part == nil || part == "shots" { try await testShots(asset, check) }
        if part == "meanwhile" { try await testMeanwhile(asset, check) }
        if part == nil || part == "plan" { try await testPlan(check) }
        if part == nil || part == "footage" {
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
            try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: copy)
            try await testFootage(copy, check)
        }
        return .object(["checks": .array(out)])
    }
    #endif

    func testShots(_ asset: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        try await testShotsToCut(asset, check)
        try await testShotMenu(asset, check)
        try await testFootageViewer(asset, check)
        try await testMeanwhile(asset, check)
        go(to: .plan, tab: "Board")
    }
}
