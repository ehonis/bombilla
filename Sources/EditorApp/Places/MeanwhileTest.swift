import AppKit
import AVFoundation
import EditorCore
import EditorKit

/// Keeps something waiting until the test has changed what it wants to.
@MainActor
final class Gate {
    private var isOpen = false, waiting: [CheckedContinuation<Void, Never>] = []
    func pass() async { if !isOpen { await withCheckedContinuation { waiting.append($0) } } }
    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

/// A disk that answers when the test says so.
struct SlowProber: MediaProber {
    let gate: Gate, real: any MediaProber
    func probe(_ url: URL) async throws -> MediaInfo {
        await gate.pass()
        return try await real.probe(url)
    }
}

/// What happens when something changes between a gesture in Plan or Footage and its turn.
extension MainWindowController {
    func testMeanwhile(_ source: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        guard let session = openSession, let before = project, let file = try? before.asset(source) else { return check("a film for what happens meanwhile", false, "") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-meanwhile-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.trashItem(at: dir, resultingItemURL: nil) }
        // The same film in other files.
        let copies = try ["Dawn", "Dusk", "Noon"].map { name in
            let url = dir.appendingPathComponent(name + ".mov").standardizedFileURL
            try FileManager.default.copyItem(at: URL(fileURLWithPath: file.path), to: url)
            let end = try FileHandle(forWritingTo: url)
            try end.seekToEnd()
            try end.write(contentsOf: Data(name.utf8))
            try end.close()
            return url
        }
        func back() async throws {
            for _ in 0..<12 where project != before { _ = try await call("history.undo", [:]); _ = await until(1) { self.project == before } }
        }
        try await testTakesMeanwhile(file, check)
        try await back()
        try await testDropMeanwhile(copies, check)
        try await back()
        try await testOneSound(file, check)
        try await testReplaced(file, by: copies[0], check)
        try await back()
        try await testLookingFor(file, by: copies[1], check)
        try await back()
        try await testSeenIsWhatGoesIn(file, check)
        try await back()
        try await testTwoDrops(copies, check)
        try await back()
        try await testTypingInFootage(file, check)
        try await testActions(file, check)
        try await back()
        try await testBusyFootage(file, dir, check)
        try await back()
        try testPromise(copies, check)
        try await testOtherProject(session, file, dir, copies, check)
        try await testCopyOpens(file, dir, copies, check)
        check("nothing of this part is left in the film", project == before, "")
    }

    func lost(_ name: String, like file: MediaAsset) -> MediaAsset {
        var a = file
        (a.id, a.name, a.path, a.fingerprint, a.marks) = (.random("media"), name, "/nowhere/" + name, name, nil)
        return a
    }

    func film(_ card: EntityID, _ media: EntityID, _ from: Double, _ to: Double) -> AttachToCard {
        AttachToCard(card: card, media: media, from: Time(seconds: from), to: Time(seconds: to))
    }

    /// The plan changes while the button waits for its turn, and a later take is never taken in silence.
    private func testTakesMeanwhile(_ file: MediaAsset, _ check: (String, Bool, String) -> Void) async throws {
        let gone = lost("Gone.mov", like: file), button = planPlace.toCut.button, board = planPlace.board
        var voice = file
        (voice.id, voice.name, voice.info.video) = (.random("media"), "Voice.wav", nil)
        let ids = (1...4).map { EntityID("mean_\($0)") }
        await perform([AddMedia(assets: [gone, voice])] + ids.map { AddCard(what: $0.raw, id: $0) }
                      + [film(ids[0], file.id, 1, 3), film(ids[0], gone.id, 1, 2), film(ids[1], file.id, 5, 6), film(ids[2], voice.id, 0, 2), film(ids[3], gone.id, 1, 2), film(ids[3], file.id, 8, 9)], in: openSession)
        _ = await until { self.mediaPanel.places[gone.id] == .missing && board.rows.contains { $0.card.id == ids[3] } }
        go(to: .plan, tab: "Board")
        window?.contentView?.layoutSubtreeIfNeeded()
        board.fit()
        check("the button tells of footage that can't be a shot", button.title == "Add 2 shots to the cut" && button.toolTip?.contains("has footage without a picture") == true, button.toolTip ?? "")
        func adds(_ id: EntityID) -> NSMenuItem? {
            guard let i = board.rows.firstIndex(where: { $0.card.id == id }) else { return nil }
            let r = board.frames[i]
            board.scrollToVisible(r)
            return board.menu(for: mouse(.rightMouseDown, NSPoint(x: r.midX, y: r.midY), in: board))?.items.first
        }
        let names = ids.map { adds($0)?.title ?? "" }
        check("the menu names a later take that goes in for a missing one", names[3] == "Add Take 2 at Playhead" && names[0] == "Add at Playhead"
              && adds(ids[3])?.toolTip?.contains("Gone.mov is missing") == true, "\(names)")

        guard let set = project, let first = set.plan.first(where: { $0.id == ids[0] })?.takes.first?.id else { return }
        let gate = Gate()
        Task { _ = try? await inTurn { await gate.pass() } }
        planPlace.toCut.press()
        await perform([DetachFromCard(card: ids[0], takes: [first])], in: openSession)
        gate.open()
        _ = await until { !self.planPlace.toCut.adding }
        let clips = project?.tracks.flatMap(\.clips).filter { $0.card.map(ids.contains) == true } ?? []
        check("a take that went away before the button's turn is not replaced by a missing one", clips.map(\.card) == [ids[1]] && clips.first?.asset == file.id
              && message?.0.contains("Added 1 shot.") == true && message?.0.contains("Gone.mov is missing") == true, "\(clips.map(\.asset.raw)), \(message?.0 ?? "")")
        await perform([RemoveCards(ids: [ids[0], ids[3]])], in: openSession)
        go(to: .plan, tab: "Board")
        let told = await until { button.title == "Go to Edit" && button.toolTip?.contains("has footage without a picture") == true }
        check("with a shot left out it does not say that every shot is in", told && button.toolTip?.contains("Every shot") == false, button.toolTip ?? "")
        // A covered shot's check on the day is not for a click to take away.
        planPlace.tab = "On the day"
        let step = revision
        board.tick(set.plan.first { $0.id == ids[1] }!)
        await board.edit?.value
        check("the check of a shot that has footage stays", revision == step, "")
        planPlace.tab = "Board"
    }

    /// Shots come and go while dropped files are read.
    private func testDropMeanwhile(_ files: [URL], _ check: (String, Bool, String) -> Void) async throws {
        guard let session = openSession, let p = project else { return }
        let names = ["drop_a", "drop_b", "drop_c"].map { EntityID($0) }
        await perform(names.map { AddCard(what: $0.raw, id: $0) }, in: session)
        func drop(at gap: PlanBoard.Gap, _ change: [any EditorCommand]) async -> [String] {
            guard let now = project else { return [] }
            let gate = Gate(), incoming = Incoming(urls: [files[0]], layers: [], in: now, prober: SlowProber(gate: gate, real: runtime.editor.prober)) {}
            let adding = addShots(incoming, at: gap, in: session)
            await perform(change, in: session)
            gate.open()
            await adding.value
            let got = project?.plan.filter { c in !p.plan.contains { $0.id == c.id } }.map(\.what) ?? []
            for _ in 0..<3 where project != now { _ = try? await call("history.undo", [:]); _ = await until(1) { self.project == now } }
            return got
        }
        let order = (project?.plan ?? []).map(\.id), a = order.firstIndex(of: names[0]) ?? 0
        let between = PlanBoard.Gap(order, at: a + 1), end = PlanBoard.Gap(order, at: order.count)
        var got = await drop(at: between, [AddCard(what: "new", index: a, id: "drop_new")])
        check("a dropped file lands in the gap it was let go over, whatever came before it", got == ["new", "drop_a", "Dawn", "drop_b", "drop_c"], "\(got)")
        got = await drop(at: between, [RemoveCards(ids: [names[0], names[1]])])
        check("with both neighbors gone it is beside the nearest one left", got == ["Dawn", "drop_c"], "\(got)")
        got = await drop(at: end, [AddCard(what: "new", id: "drop_new")])
        check("one dropped at the end stays at the end", got == ["drop_a", "drop_b", "drop_c", "new", "Dawn"], "\(got)")
    }

    /// The film and the take in the viewer never sound together, and nothing sounds unseen.
    private func testOneSound(_ file: MediaAsset, _ check: (String, Bool, String) -> Void) async throws {
        let card = footagePlace.card, viewer = card.viewer, film = runtime.player
        func watch() async -> Bool {
            go(to: .footage)
            card.showProject()
            mediaPanel.select([file.id])
            card.browser.grid.revealPicked()
            comeForward()
            press(49, " ", [])
            return await until { viewer.isPlaying }
        }
        let watched = await watch()
        film.play()
        let one = await until { film.isPlaying && !viewer.isPlaying }
        press(49, " ", [])
        let two = await until { viewer.isPlaying && !film.isPlaying }
        press(40, "k", [])
        _ = await until { !viewer.isPlaying }
        film.play()
        _ = await until { film.isPlaying }
        press(37, "l", [])
        let three = await until { viewer.isPlaying && !film.isPlaying }
        check("the film and a take never sound together, whichever starts", watched && one && two && three, "\(one) \(two) \(three)")
        window?.miniaturize(nil)
        let small = await until(5) { !viewer.isPlaying }
        check("minimizing the window stops the take", small && viewer.isOpen, "")
        _ = await until { self.window?.isMiniaturized == true }
        window?.deminiaturize(nil)
        _ = await until { self.window?.isMiniaturized == false }
        comeForward()
        press(49, " ", [])
        let again = await until { viewer.isPlaying }
        NotificationCenter.default.post(name: NSApplication.didHideNotification, object: nil)
        check("hiding the app stops it too", again && !viewer.isPlaying, "")
        press(53, "\u{1b}", [])
        _ = await until { !viewer.isOpen }
    }

    /// Another file comes in the place of the one that plays.
    private func testReplaced(_ file: MediaAsset, by url: URL, _ check: (String, Bool, String) -> Void) async throws {
        let viewer = footagePlace.card.viewer
        func plays() -> String? { (viewer.player?.currentItem?.asset as? AVURLAsset)?.url.lastPathComponent }
        _ = try await call("ui.footage", ["media": .array([.string(file.id.raw)]), "play": .bool(true)])
        _ = await until { viewer.isPlaying }
        let same = viewer.player
        await perform([MarkMedia(id: file.id, from: Time(seconds: 1), to: Time(seconds: 4))], in: openSession)
        let marked = await until { viewer.item?.asset.marks?.duration == Time(seconds: 3) }
        check("new marks leave the take playing", marked && viewer.player === same && viewer.isPlaying, "")
        _ = try await call("media.relink", ["id": .string(file.id.raw), "path": .string(url.path)])
        let swapped = await until { viewer.item?.asset.path == url.path && plays() == url.lastPathComponent && viewer.isPlaying }
        check("a file put in the place of the one that plays is the one that is shown", swapped && viewer.reading == url.path && viewer.player !== same, "\(plays() ?? "nothing") for \(viewer.item?.name ?? "")")
        viewer.close()
    }

    /// An agent that shows a take waits for a person who types, also when Footage is in front already.
    private func testTypingInFootage(_ file: MediaAsset, _ check: (String, Bool, String) -> Void) async throws {
        let card = footagePlace.card, grid = card.browser.grid, search = card.browser.search
        go(to: .footage)
        card.showProject()
        mediaPanel.select([])
        comeForward()
        func shows() async -> String? {
            do {
                try await EditContext.$current.withValue(EditContext(author: Author(kind: .agent, name: "Agent", id: "meanwhile"))) {
                    _ = try await call("ui.footage", ["media": .array([.string(file.id.raw)]), "play": .bool(true)])
                }
                return nil
            } catch { return "\(error)" }
        }
        window?.makeFirstResponder(search)
        search.currentEditor()?.insertText("o")
        _ = await until { search.stringValue == "o" }
        let editor = window?.firstResponder, typing = (window as? EditorWindow)?.typing == true, no = await shows()
        check("an agent's take does not interrupt a search", typing && no?.contains("typing") == true && search.stringValue == "o" && window?.firstResponder === editor && grid.picked.isEmpty && !card.viewer.isOpen, no ?? "it was shown")
        card.browser.showAll()
        window?.makeFirstResponder(grid)
        togglePalette()
        let refused = await shows()
        check("nor the palette", palette != nil && refused != nil && !card.viewer.isOpen && grid.picked.isEmpty, refused ?? "it was shown")
        palette?.dismiss()
        window?.makeFirstResponder(grid)
        let shown = await shows()
        check("with nobody typing it is shown", shown == nil && card.viewer.item?.id == file.id, shown ?? "")
        card.viewer.close()
    }

    /// The footer, the button, the box in the viewer and Return say and do the same.
    private func testActions(_ file: MediaAsset, _ check: (String, Bool, String) -> Void) async throws {
        let card = footagePlace.card, grid = card.browser.grid, viewer = card.viewer
        let gone = [lost("0 Ridge.mov", like: file), lost("0 Summit.mov", like: file)]
        await perform([AddMedia(assets: gone)], in: openSession)
        _ = await until { gone.allSatisfy { self.mediaPanel.places[$0.id] == .missing } }
        go(to: .footage)
        card.showProject()
        mediaPanel.select(gone.map(\.id))
        check("with every file missing the button asks where they are, as Return does", card.toCut.title == "Locate…" && !card.toCut.isHidden && card.note.stringValue.hasPrefix("2 files are missing · Return locates the first"), card.toCut.title)
        mediaPanel.select([gone[0].id, file.id])
        grid.revealPicked()
        comeForward()
        press(49, " ", [])
        let first = grid.items.first { grid.picked.contains($0.id) }?.id
        check("Space plays the first file that is here", await until { viewer.item?.id == file.id } && first == gone[0].id, viewer.item?.name ?? "nothing")
        viewer.close()
        mediaPanel.select([file.id])
        press(49, " ", [])
        _ = await until { viewer.isOpen }
        check("the footer under one file in the viewer says what Return does", card.note.stringValue.hasPrefix("Return adds \(file.name)") && card.toCut.title == "Add to cut", card.note.stringValue)
        viewer.close()
    }

    /// Another project is opened while the button waits for its turn, and while a card's file plays.
    private func testOtherProject(_ session: EditorSession, _ file: MediaAsset, _ dir: URL, _ files: [URL], _ check: (String, Bool, String) -> Void) async throws {
        func opened(_ path: String) async -> Bool { await until(8) { self.openSession?.url.path == path && self.revision >= 0 && self.project != nil } }
        let mine = EntityID("other_mine"), theirs = EntityID("other_theirs")
        await perform([AddCard(what: "Mine", id: mine), film(mine, file.id, 1, 2)], in: session)
        go(to: .plan, tab: "Board")
        _ = await until { if case .add = self.planPlace.toCut.state { true } else { false } }
        let gate = Gate(), home = session.url.path, was = project
        Task { _ = try? await inTurn { await gate.pass() } }
        planPlace.toCut.press()
        _ = try await call("project.create", ["path": .string(dir.appendingPathComponent("Other").path), "preset": .string("reel")])
        guard let other = await runtime.editor.session, await opened(other.url.path) else { gate.open(); return check("another project to open", false, "") }

        // Its plan is empty, and files dropped there are its first shots.
        go(to: .plan, tab: "Board")
        window?.contentView?.layoutSubtreeIfNeeded()
        let start = planPlace.start, empty = project, step = revision, drag = FakeDrag([files[1], files[2]], in: window)
        drag.draggingLocation = start.convert(NSPoint(x: start.cardRect.midX, y: start.cardRect.midY), to: nil)
        // AppKit asks the view under the mouse that takes files.
        var under = window?.contentView?.superview?.hitTest(drag.draggingLocation)
        while let v = under, v.registeredDraggedTypes.isEmpty { under = v.superview }
        let takes = under?.draggingUpdated(drag), label = start.dropLabel, took = under?.performDragOperation(drag)
        let made = await until(8) { self.project?.plan.count == 2 }
        check("files dropped on an empty plan are its first shots, in one step", under === start && takes == .copy && label == "Add 2 shots" && took == true && made && revision == step + 1
              && project?.plan.map(\.what) == ["Dusk", "Noon"] && project?.plan.allSatisfy { $0.takes.count == 1 } == true && start.isHidden, "\(project?.plan.map(\.what) ?? []), \(revision - step) steps")
        if made { _ = try await call("history.undo", [:]) }
        check("and one undo takes them back with their files", await until { self.project == empty }, "")

        await perform([AddMedia(assets: [file]), AddCard(what: "Theirs", id: theirs), film(theirs, file.id, 4, 5)], in: other)
        _ = await until { if case .add = self.planPlace.toCut.state { true } else { false } }
        let now = await other.project, at = timeline.playhead
        gate.open()
        _ = await until { !self.planPlace.toCut.adding }
        check("a button pressed in one project adds nothing to another that is open by its turn", await other.project == now && here == .plan && timeline.selection.isEmpty && timeline.playhead == at,
              "\(now.tracks.flatMap(\.clips).count) clips, \(here.rawValue)")
        check("and says so", message?.0.contains("Another project is open now") == true, message?.0 ?? "")

        // A file of a folder belongs to no project. Its sound still ends with the one it played beside.
        let card = footagePlace.card, viewer = card.viewer
        go(to: .footage)
        card.open(.init(title: "Takes", path: dir.path, symbol: "folder"))
        _ = await until(10) { card.rows.count == 3 && card.listing == nil }
        comeForward()
        if let item = card.browser.grid.items.first { card.browser.grid.pick(item, flags: []) }
        press(37, "l", [])
        let plays = await until { viewer.isPlaying }
        card.tickNone()
        let off = viewer.check.state == .off && card.ticked.isEmpty
        card.tickAll()
        let on = viewer.check.state == .on && card.ticked.count == 3
        card.tickNone()
        press(36, "\r", [])
        check("the box in the viewer, the count and Return go by the same checks", await until { card.ticked.count == 1 } && plays && off && on && viewer.check.state == .on
              && card.note.stringValue.hasPrefix("1 checked"), "\(off) \(on), \(card.ticked.count), \(card.note.stringValue)")
        let sounds = viewer.isPlaying
        _ = try await call("project.open", ["path": .string(home)])
        let returned = await opened(home)
        check("another project stops the sound of a folder's file", returned && sounds && !viewer.isPlaying, "played \(sounds)")
        viewer.close()
        card.showProject()
        check("nothing came into the first project either", project == was, "")
        go(to: .plan, tab: "Board")
        await perform([RemoveCards(ids: [mine])], in: openSession)
    }
}
