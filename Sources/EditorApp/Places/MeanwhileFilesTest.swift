import AppKit
import EditorCore
import EditorKit

/// What happens when a file is replaced, a disk is slow or another project opens at the worst moment.
extension MainWindowController {
    /// The button has looked for the files and waits for its turn when `change` comes.
    private func pressed(_ change: () async throws -> Void) async throws {
        let gate = Gate()
        Task { _ = try? await inTurn { await gate.pass() } }
        _ = await until { self.turn != nil }
        let held = turn
        planPlace.toCut.press()
        let looked = await until { self.turn != held }
        try await change()
        gate.open()
        _ = await until { !self.planPlace.toCut.adding }
        if !looked { show("The button never got to its turn") }
    }

    /// Between the look and the write: the file, the take, the lock.
    func testSeenIsWhatGoesIn(_ file: MediaAsset, _ check: (String, Bool, String) -> Void) async throws {
        guard let session = openSession, let main = project?.tracks.first(where: { $0.kind == .main })?.id else { return }
        let gone = lost("Lost.mov", like: file), card = EntityID("seen_card"), button = planPlace.toCut.button
        await perform([AddMedia(assets: [gone]), AddCard(what: "Seen", id: card), film(card, gone.id, 1, 2)], in: session)
        _ = try await call("media.relink", ["id": .string(gone.id.raw), "path": .string(file.path)])
        go(to: .plan, tab: "Board")
        _ = await until { button.title == "Add 1 shot to the cut" && button.isEnabled }
        let before = project?.tracks
        try await pressed {
            _ = try await call("history.undo", [:])
            _ = await until { self.project?.media.first { $0.id == gone.id }?.path == gone.path }
        }
        check("a file that went back to a missing one before the button's turn stays out", project?.tracks == before && here == .plan
              && message?.0 == "The files of these shots are missing. Locate them in Footage.", message?.0 ?? "")

        _ = try await call("media.relink", ["id": .string(gone.id.raw), "path": .string(file.path)])
        _ = await until { button.isEnabled && button.title == "Add 1 shot to the cut" }
        await perform([SetTrack(id: main, locked: true)], in: session)
        planPlace.toCut.press()
        _ = await until { !self.planPlace.toCut.adding }
        check("only a locked Main asks to unlock it", message?.0 == "Main is locked. Unlock it, then add the shots.", message?.0 ?? "")
        await perform([SetTrack(id: main, locked: false)], in: session)
        try await testWords(card, in: session, check)
        let whole = project
        await perform([RemoveTrack(id: main, force: true)], in: session)
        planPlace.toCut.press()
        _ = await until { !self.planPlace.toCut.adding }
        check("without a main track it says how to get one back", here == .plan
              && message?.0 == "This film has no main track, so no shots were added. Undo its removal, or ask an agent to add one.", message?.0 ?? "")
        _ = try await call("history.undo", [:])
        _ = await until { self.project == whole }
        guard let take = project?.plan.first(where: { $0.id == card })?.takes.first?.id else { return }
        try await pressed { await perform([DetachFromCard(card: card, takes: [take])], in: session) }
        check("with none of the shots left it says that the plan changed", project?.tracks.flatMap(\.clips).contains { $0.card == card } == false
              && message?.0 == "The plan changed. None of those shots still needs adding.", message?.0 ?? "")

        // Less than a frame, though rounding makes it one: the button, the menu and the shot's own button agree.
        let frame = project?.settings.frameRate.frameDuration.seconds ?? 0
        await perform([film(card, file.id, 1, 1 + frame * 0.7)], in: session)
        planPanel.show(card: card)
        let board = planPlace.board
        _ = await until { board.rows.first { $0.card.id == card }?.card.takes.count == 1 }
        window?.contentView?.layoutSubtreeIfNeeded()
        board.fit()
        guard let i = board.rows.firstIndex(where: { $0.card.id == card }), let blink = board.rows[i].card.takes.first else { return }
        board.scrollToVisible(board.frames[i])
        let item = board.menu(for: mouse(.rightMouseDown, NSPoint(x: board.frames[i].midX, y: board.frames[i].midY), in: board))?.items.first
        let own = planPanel.controls["take.add.\(blink.id)"]
        check("a take shorter than a frame goes in nowhere, and each way says why", item?.isEnabled == false && item?.toolTip?.contains("at least one frame") == true
              && own?.isEnabled == false && button.toolTip?.contains("has less than a frame of footage") == true, "\(item?.title ?? "") \(own?.isEnabled == true), \(button.toolTip ?? "")")
    }

    /// Every refusal on the way into the cut that names a tool or an id to an agent. A person reads neither.
    private func testWords(_ card: EntityID, in session: EditorSession, _ check: (String, Bool, String) -> Void) async throws {
        let p = await session.project, takes = p.plan.flatMap(\.takes).map(\.id)
        var empty = p, bare = p, done = p
        empty.plan = []
        bare.tracks.removeAll { $0.kind == .main }
        var errors: [(any Error, Project)] = [(EditorError.otherProject, p)]
        func prepare(_ add: AddShotsToCut, in p: Project) -> AddShotsToCut {
            var add = add
            do { try add.prepare(in: p) } catch { errors.append((error, p)) }
            return add
        }
        _ = prepare(AddShotsToCut(), in: empty)
        _ = prepare(AddShotsToCut(cards: [card], takes: []), in: p)
        _ = prepare(AddShotsToCut(cards: [card]), in: bare)
        do { try prepare(AddShotsToCut(cards: [card]), in: p).apply(to: &done) } catch { errors.append((error, p)) }
        _ = prepare(AddShotsToCut(cards: [card]), in: done)
        do { try AddShotsToCut(cards: [card]).apply(to: &done) } catch { errors.append((error, p)) }
        do { _ = try await session.apply([]) } catch { errors.append((error, p)) }
        let names = ToolCatalog.all.map(\.name), ids = ([card] + takes + p.media.map(\.id) + p.tracks.map(\.id)).map(\.raw)
        let said = errors.map { PlanToCut.words(for: $0.0, in: $0.1) }
        let bad = said.filter { words in (names + names.map { $0.replacingOccurrences(of: ".", with: "_") } + ids).contains { words.contains($0) } }
        check("no refusal shows a person the name of a tool or an id", errors.count == 7 && errors.allSatisfy { ($0.0 as? EditorError)?.code == .invalid }
              && said[0] == "Another project is open now, so no shots were added." && bad.isEmpty, "\(errors.count) errors, \(bad)")
    }

    /// Two drops into one gap, read in either order.
    func testTwoDrops(_ files: [URL], _ check: (String, Bool, String) -> Void) async throws {
        guard let session = openSession, let p = project, files.count > 2 else { return }
        let names = ["two_a", "two_b", "two_c"].map { EntityID($0) }
        await perform(names.map { AddCard(what: $0.raw, id: $0) }, in: session)
        guard let set = project else { return }
        func plan() -> [String] { project?.plan.filter { c in !p.plan.contains { $0.id == c.id } }.map(\.what) ?? [] }
        func slow(_ url: URL, _ gate: Gate) -> Incoming { Incoming(urls: [url], layers: [], in: set, prober: SlowProber(gate: gate, real: runtime.editor.prober)) {} }
        func back() async throws { for _ in 0..<4 where project != set { _ = try await call("history.undo", [:]); _ = await until(1) { self.project == set } } }
        let order = set.plan.map(\.id), a = order.firstIndex(of: names[0]) ?? 0
        let between = PlanBoard.Gap(order, at: a + 1), end = PlanBoard.Gap(order, at: order.count)
        // One of the disks answers last, and a drop between the two is no film at all.
        func drop(at gap: PlanBoard.Gap, secondLast: Bool = false, _ change: [any EditorCommand] = []) async -> Bool {
            let last = Gate(), others = Gate(), bad = files[0].deletingLastPathComponent().appendingPathComponent("Broken.mov")
            let one = slow(files[0], secondLast ? others : last), no = slow(bad, others), two = slow(files[1], secondLast ? last : others)
            let works = [one, no, two].map { addShots($0, at: gap, in: session) }
            others.open()
            for read in [secondLast ? one : two, no] { await read.reading?.value }
            if secondLast { await works[0].value }
            // Edits of the person go on meanwhile.
            let free = (try? await inTurn { true }) == true
            if !change.isEmpty { await perform(change, in: session) }
            let waited = !plan().contains("Dusk")
            last.open()
            for work in works { await work.value }
            return free && waited
        }
        let step = revision, ordered = await drop(at: between), got = plan(), steps = revision - step
        _ = try await call("history.undo", [:])
        let one = await until { plan() == ["two_a", "Dawn", "two_b", "two_c"] }
        check("two drops into one gap stay in the order they were made, whichever disk is faster", ordered && got == ["two_a", "Dawn", "Dusk", "two_b", "two_c"], "\(got)")
        check("each is a step of its own, and a broken one between them holds nothing up", steps == 2 && one && !planPanel.waitsForCard, "\(steps) steps, \(plan())")
        try await back()
        let after = await drop(at: between, secondLast: true)
        check("also when the second disk is the slow one", after && plan() == ["two_a", "Dawn", "Dusk", "two_b", "two_c"], "\(plan())")
        try await back()
        _ = await drop(at: between, [RemoveCards(ids: [names[1], names[2]])])
        check("also with the shots after the gap gone", plan() == ["two_a", "Dawn", "Dusk"], "\(plan())")
        try await back()
        _ = await drop(at: end)
        check("and at the end", plan() == ["two_a", "two_b", "two_c", "Dawn", "Dusk"], "\(plan())")
        try await back()
    }

    /// Keys go through the app's queue. What comes in behind them shows that they had their turn.
    private func keysHandled() async -> Bool {
        var came = false
        let watch = NSEvent.addLocalMonitorForEvents(matching: .applicationDefined) { event in
            guard event.data1 == 78 else { return event }
            came = true
            return nil
        }
        defer { watch.map(NSEvent.removeMonitor) }
        if let last = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                                         subtype: 0, data1: 78, data2: 0) { NSApp.postEvent(last, atStart: false) }
        return await until { came }
    }

    /// The viewer while nobody knows yet where the new file is.
    func testLookingFor(_ file: MediaAsset, by url: URL, _ check: (String, Bool, String) -> Void) async throws {
        let card = footagePlace.card, viewer = card.viewer, gate = Gate()
        defer { mediaPanel.beforeLooking = nil; gate.open() }
        _ = try await call("ui.footage", ["media": .array([.string(file.id.raw)]), "play": .bool(true)])
        _ = await until { viewer.isPlaying }
        comeForward()
        let tracks = project?.tracks, link = url.deletingLastPathComponent().appendingPathComponent("Linked.mov")
        try FileManager.default.copyItem(at: url, to: link)
        defer { try? FileManager.default.removeItem(at: link) }
        mediaPanel.beforeLooking = { await gate.pass() }
        _ = try await call("media.relink", ["id": .string(file.id.raw), "path": .string(link.path)])
        let says = await until { viewer.screen.message == "Looking for Linked.mov…" }
        let note = card.note.stringValue, off = !card.toCut.isEnabled
        press(36, "\r", [])
        press(49, " ", [])
        let handled = await keysHandled()
        check("while a file is looked for the viewer says so", says && !viewer.canPlay, viewer.screen.message)
        check("and nothing offers to play or to add it", note == "Looking for Linked.mov… · Esc closes" && off && handled && project?.tracks == tracks && viewer.isOpen && here == .footage, note)
        gate.open()
        let plays = await until { viewer.isPlaying && viewer.reading == link.path }
        check("once it is here it plays, and can be added", plays && viewer.screen.message.isEmpty && project?.tracks == tracks && card.toCut.isEnabled && card.toCut.title == "Add to cut"
              && card.note.stringValue.hasPrefix("Return adds Linked.mov") && card.note.stringValue.contains("Space plays and pauses"), card.note.stringValue)

        let hold = Gate(), away = url.deletingLastPathComponent().appendingPathComponent("Away.mov")
        try FileManager.default.copyItem(at: url, to: away)
        mediaPanel.beforeLooking = { await hold.pass() }
        _ = try await call("media.relink", ["id": .string(file.id.raw), "path": .string(away.path)])
        _ = await until { viewer.item?.asset.path == away.path }
        try FileManager.default.removeItem(at: away)
        hold.open()
        let missing = await until { viewer.screen.message == "Away.mov is missing." }
        check("one that is missing offers to locate it, and no keys that play", missing && card.toCut.title == "Locate…" && card.toCut.isEnabled
              && card.note.stringValue == "Away.mov is missing · Return locates it · Esc closes", card.note.stringValue)
        viewer.close()
    }

    /// What a drop on an empty plan promises, and that a text is not taken anywhere.
    func testPromise(_ files: [URL], _ check: (String, Bool, String) -> Void) throws {
        let dir = files[0].deletingLastPathComponent(), text = dir.appendingPathComponent("Notes.txt"), folder = dir.appendingPathComponent("Takes", isDirectory: true)
        try Data("text".utf8).write(to: text)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { for url in [text, folder] { try? FileManager.default.removeItem(at: url) } }
        let start = planPlace.start
        func says(_ urls: [URL]) -> String {
            let drag = FakeDrag(urls, in: window), takes = start.draggingUpdated(drag)
            defer { start.draggingExited(drag) }
            return takes == .copy ? start.dropLabel : takes == [] && start.dropLabel.isEmpty ? "-" : "?"
        }
        let all = [[text], [folder], [text, folder], [text, folder, files[0]], [files[0], files[1]], [files[0], dir.appendingPathComponent("A001_C002")]].map(says)
        check("a drop promises a shot for what is footage by its name, and no more", all == ["-", "-", "-", "Add 1 shot", "Add 2 shots", "Make shots from these files"], "\(all)")
        let bad = FakeDrag([text, folder], in: window), step = revision
        check("a text or a folder is turned away", !start.performDragOperation(bad) && planPlace.board.draggingUpdated(bad) == [] && planStrip.draggingUpdated(bad) == [] && revision == step, "")
    }

    /// An agent asks for Footage while an import runs there and the person edits.
    func testBusyFootage(_ file: MediaAsset, _ dir: URL, _ check: (String, Bool, String) -> Void) async throws {
        let card = footagePlace.card, gate = Gate(), film = runtime.player, previews = card.withPreviews.state
        go(to: .footage)
        card.open(.init(title: "Takes", path: dir.path, symbol: "folder"))
        _ = await until(10) { !card.rows.isEmpty && card.listing == nil }
        card.withPreviews.state = .off
        card.tickNone()
        if let item = card.browser.grid.items.first(where: { $0.name == "Noon.mov" }) { card.tick(only: item, true) }
        beforeTool = { await gate.pass() }
        card.importButton.performClick(nil)
        beforeTool = nil
        let busy = await until { card.busy }
        go(to: .edit)
        let clip = project?.tracks.first { $0.kind == .main }?.clips.first?.id
        timeline.select(clip.map { [$0] } ?? [])
        timeline.go(to: .zero)
        film.play()
        _ = await until { film.isPlaying }
        var why = ""
        do {
            try await EditContext.$current.withValue(EditContext(author: Author(kind: .agent, name: "Agent", id: "busy"))) {
                _ = try await call("ui.footage", ["media": .array([.string(file.id.raw)]), "play": .bool(true)])
            }
        } catch { why = "\(error)" }
        check("an import that runs refuses an agent before anything moves", busy && why.contains("import that is running") && here == .edit && film.isPlaying && timeline.selection == (clip.map { [$0] } ?? []), "\(here.rawValue), \(why)")
        film.pause()
        gate.open()
        _ = await until(20) { !card.busy }
        card.withPreviews.state = previews
        card.showProject()
    }

    /// A copy of the project, with the same ids in it, opens between a gesture and the tool it calls.
    func testCopyOpens(_ file: MediaAsset, _ dir: URL, _ files: [URL], _ check: (String, Bool, String) -> Void) async throws {
        guard let home = openSession?.url.path else { return }
        let shot = EntityID("copy_shot"), next = EntityID("copy_next"), copy = dir.appendingPathComponent("Copy.bombilla", isDirectory: true)
        let old = dir.appendingPathComponent("Old.png"), new = dir.appendingPathComponent("New.png")
        await perform([AddCard(what: "Shot", id: shot), AddCard(what: "Next", id: next), film(shot, file.id, 1, 2), UpdateCard(id: shot, reference: old.path)], in: openSession)
        guard let take = project?.plan.first(where: { $0.id == shot })?.takes.first?.id else { return }
        try FileManager.default.copyItem(at: URL(fileURLWithPath: home), to: copy)
        func opened(_ path: String) async -> Bool {
            if openSession?.url.path != path { _ = try? await call("project.open", ["path": .string(path)]) }
            return await until(8) { self.openSession?.url.path == path && self.project?.plan.contains { $0.id == next } == true }
        }
        var said: [String] = []
        onMessage = { said.append($0) }
        defer { onMessage = nil }
        defer { beforeTool = nil }
        func refusals() -> Int { said.count { $0.contains("Another project is open now") } }
        let gestures: [(String, (EditorSession) async -> Void)] = [
            ("Import files", { await self.importToPool([files[2]], in: $0) }),
            ("Locate", { await self.locate(file, at: files[2], in: $0) }),
            ("Find missing files", { await self.findFootage(in: dir, for: $0) }),
            ("the words of a shot", { _ in self.planPanel.run("plan.update", ["id": .string(shot.raw), "what": .string("Changed")]) }),
            ("the target", { _ in self.planPlace.bar.target.onValueChange?(37, true) }),
            ("a shot moved on the strip", { _ in self.moveOnStrip(next, before: shot) }),
        ]
        for (name, act) in gestures {
            guard await opened(home), let mine = openSession else { return check("the project again for \(name)", false, "") }
            go(to: name.contains("strip") ? .edit : name.contains("shot") || name.contains("target") ? .plan : .footage)
            window?.contentView?.layoutSubtreeIfNeeded()
            let was = await mine.project
            var ran = false
            said = []
            beforeTool = { [weak self] in
                // Plan also reads its notes when it comes up. Only the gesture's own tool is meant for a project.
                guard EditContext.current.session === mine else { return }
                self?.beforeTool = nil
                _ = try? await self?.call("project.open", ["path": .string(copy.path)])
                ran = true
            }
            await act(mine)
            let came = await until { ran }, open = await opened(copy.path), switched = came && open
            beforeTool = nil
            let told = await until { refusals() > 0 }
            let theirs = await runtime.editor.session?.project, left = await mine.project
            check("\(name): another project that opens before the tool runs keeps its own, and so does the first", switched && told && theirs == was && left == was && window?.attachedSheet == nil,
                  "\(switched) \(theirs == was) \(left == was) \(said)")
        }
        // An edit waits for the one before it, and the other project is open by its turn, with a picture of its own up.
        func twoUpShows() -> Bool { previewShown && playerView.showsPair && playerView.pair.shown.allSatisfy { $0 != nil } }
        func bladeShows() -> Bool { previewShown && filmStill.time == .zero && playerView.stillImage != nil }
        let pictures: [(String, (Clip) -> Void, () -> Bool)] = [
            ("two frames", { let side = TwoUp.Side(clip: $0, title: "Clip"); self.twoUp.show(side, side) }, twoUpShows),
            ("frame under the blade", { _ in self.filmStill.show(.zero) }, bladeShows),
        ]
        for (name, show, shows) in pictures {
            guard await opened(home), let mine = openSession else { return check("the project again for the \(name)", false, "") }
            go(to: .plan, tab: "Board")
            let was = await mine.project, gate = Gate()
            var held = false
            said = []
            beforeTool = {
                guard EditContext.current.session === mine else { return }
                held = true
                await gate.pass()
            }
            for card in [next, shot] { planPanel.run("plan.update", ["id": .string(card.raw), "what": .string("Changed")]) }
            let waited = await until { held }, switched = await opened(copy.path)
            go(to: .edit)
            if let clip = project?.tracks.first(where: { $0.kind == .main })?.clips.first { show(clip) }
            let up = await until(4) { shows() }
            gate.open()
            let told = await until { refusals() == 2 }
            beforeTool = nil
            // A preview that ends is taken away a moment later.
            await pause(0.5)
            let stays = shows(), theirs = await runtime.editor.session?.project, left = await mine.project
            clearStills()
            check("an edit whose turn comes after another project opened says so as well, changes neither and leaves the \(name) there", waited && switched && up && told && stays && theirs == was && left == was,
                  "\(waited) \(switched) up \(up) stays \(stays) \(theirs == was) \(left == was) \(said)")
        }
        // A menu and a file panel stay open as long as the person likes.
        func answered(_ name: String, _ act: () async -> Bool) async {
            guard await opened(home), let mine = openSession else { return check("the project again for \(name)", false, "") }
            let was = await mine.project
            said = []
            let acted = await act(), told = await until { refusals() > 0 }
            let theirs = await runtime.editor.session?.project, left = await mine.project
            check("\(name): another project that opens before the answer keeps its own, and so does the first", acted && told && openSession?.url.path == copy.path && theirs == was && left == was,
                  "\(acted) \(theirs == was) \(left == was) \(said)")
        }
        func attachItem() -> NSMenuItem? {
            go(to: .edit)
            window?.contentView?.layoutSubtreeIfNeeded()
            guard let row = timeline.rows.first(where: { $0.track.kind == .main }), let clip = row.track.clips.first else { return nil }
            timeline.select([clip.id])
            // A long film with many tracks may be scrolled anywhere. The names and the ruler cover two sides of it.
            let all = timeline.clipRect(clip, in: row), top = timeline.rulerBottom - timeline.rulerTop
            timeline.scrollView?.contentView.scroll(to: NSPoint(x: max(0, all.minX - timeline.header), y: max(0, all.minY - top - 4)))
            let seen = timeline.visibleRect, box = all.intersection(NSRect(x: seen.minX + timeline.header, y: timeline.rulerBottom, width: seen.width, height: seen.height))
            return timeline.menu(for: mouse(.rightMouseDown, NSPoint(x: box.midX, y: box.midY)))?.item(withTitle: "Attach to Shot")?.submenu?.items.first { $0.title.hasSuffix("  Next") }
        }
        func choose(_ item: NSMenuItem?) -> Bool { item?.action.map { NSApp.sendAction($0, to: item?.target, from: item) } == true }
        func replace(_ answer: @escaping @MainActor () async -> URL?) -> Bool {
            go(to: .plan, tab: "Board")
            planPanel.show(card: shot)
            planPanel.askForPicture = answer
            guard let button = planPanel.controls["card.replace"] as? NSButton else { return false }
            button.performClick(nil)
            return true
        }
        let asks = planPanel.askForPicture
        defer { planPanel.askForPicture = asks }
        await answered("Attach to Shot on the timeline") {
            let item = attachItem()
            let clips = timeline.selection, other = await opened(copy.path)
            // The same clip is selected there, so nothing but the project tells them apart.
            timeline.select(Array(clips))
            return other && !timeline.selection.isEmpty && choose(item)
        }
        await answered("the reference picture of a shot") {
            var other = false
            let pressed = replace { other = await opened(copy.path); return new }
            return await until(8) { other } && pressed
        }
        // And with no other project in between both do what they say.
        if await opened(home), let clip = project?.tracks.first(where: { $0.kind == .main })?.clips.first?.id {
            let chosen = choose(attachItem())
            let attached = await until { self.project?.cardsByClip()[clip] == next }
            if attached { _ = try await call("history.undo", [:]) }
            let pressed = replace { new }
            let replaced = await until { self.project?.plan.first { $0.id == shot }?.reference == new.path }
            if replaced { _ = try await call("history.undo", [:]) }
            _ = await until { self.project?.plan.first { $0.id == shot }?.reference == old.path }
            check("in their own project both change the shot", chosen && attached && pressed && replaced, "\(chosen) \(attached) \(pressed) \(replaced)")
        }
        // A press whose work starts only after the other project is open, and a drop that is still read.
        guard await opened(home), let mine = openSession, let p = project else { return }
        let gate = Gate(), slow = Incoming(urls: [files[2]], layers: [], in: p, prober: SlowProber(gate: gate, real: runtime.editor.prober)) {}
        let drop = addShots(slow, at: .init(p.plan.map(\.id), at: 1), in: mine)
        _ = await opened(copy.path)
        let now = project
        await addTake(take, of: shot, in: mine)
        gate.open()
        await drop.value
        check("a take and a drop of the project before leave the next one alone", project == now && !planPanel.waitsForCard && message?.0.contains("Another project is open now") == true, message?.0 ?? "")
        // The next drop goes in, whatever became of the one before.
        if let open = openSession, let p = project {
            await addShots(Incoming(library: [file]), at: .init(p.plan.map(\.id), at: p.plan.count), in: open).value
            check("the next drop opens its own shot", project?.plan.count == p.plan.count + 1 && planPanel.open == project?.plan.last?.id, "")
        }
        // A project that was opened again has no steps to undo, so the cards go out by hand.
        _ = await opened(home)
        await perform([RemoveCards(ids: [shot, next])], in: openSession)
    }

    private func moveOnStrip(_ id: EntityID, before other: EntityID) {
        let strip = planStrip
        guard let a = strip.plan.rows.first(where: { $0.card.id == id }), let b = strip.plan.rows.first(where: { $0.card.id == other }) else { return }
        let from = strip.rect(of: a).midX, to = strip.rect(of: b).minX + 1
        strip.mouseDown(with: mouse(.leftMouseDown, NSPoint(x: from, y: 20), in: strip))
        for k in 1...3 { strip.mouseDragged(with: mouse(.leftMouseDragged, NSPoint(x: from + (to - from) * CGFloat(k) / 3, y: 20), in: strip)) }
        strip.mouseUp(with: mouse(.leftMouseUp, NSPoint(x: to, y: 20), in: strip))
    }
}
