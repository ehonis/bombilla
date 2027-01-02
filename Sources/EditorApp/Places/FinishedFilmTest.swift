import AppKit
import ApplicationServices
import EditorCore
import EditorKit
import MediaEngine
import Posting

/// The self-test's part on a film after its export: the file in the person's hands, a draft that
/// holds an older cut, and what the Mac shows. Pretended accounts, and nothing leaves the app.
extension MainWindowController {
    func testFinishedFilm(_ check: (String, Bool, String) -> Void) async throws {
        #if DEBUG
        guard ProcessInfo.processInfo.environment["BOMBILLA_FAKE_PLATFORMS"] == "connected", let app = NSApp.delegate as? AppDelegate, let posting = app.posting, let window,
              let track = project?.tracks.first(where: { $0.kind == .main }) else { return }
        let form = sharePlace.form, before = window.frame, folder = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-film-\(UUID().uuidString)")
        let wasDraft = form.draft
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var did: [String] = []
        FinishedFile.instead = { what, file in did.append("\(what) \(file.lastPathComponent)") }
        let board = NSPasteboard(name: .init("bombilla-test-\(UUID().uuidString)"))
        FinishedFile.board = board
        var drafts: [String] = []
        defer {
            FinishedFile.instead = nil
            FinishedFile.board = .general
            ExportNews.away = { !NSApp.isActive }
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: folder)
        }
        comeForward()
        await listen()
        resize(width: 1440, height: 900)
        go(to: .share, tab: "Export")
        await form.loadRecent()

        // As an agent does it, with the preset whose parts are in the cache already.
        let preset = form.recent.first?.record.preset ?? "reel", file = folder.appendingPathComponent("Ridge.mp4"), asked = Notices.asked
        func exported(_ u: URL) async throws {
            let job = try await call("export.start", ["path": .string(u.path), "preset": .string(preset), "draft": .bool(true)])["jobId"]?.stringValue ?? ""
            _ = try await runtime.jobs.wait(job, timeout: 180)
            await form.loadRecent()
        }
        var bar = false
        let dock = Task { while !Task.isCancelled { if DockProgress.shown != nil, NSApp.dockTile.contentView is DockProgress { bar = true }; try? await Task.sleep(for: .milliseconds(30)) } }
        try await exported(file)
        let cleared = await until { DockProgress.shown == nil && NSApp.dockTile.contentView == nil }
        dock.cancel()
        check("the Dock icon shows an agent's export and is itself again after it", bar && cleared, "\(bar) \(cleared)")
        let first = form.recent.first
        var listed = false
        if let first { listed = first.path == file.path && first.record.preset == preset && first.facts.contains(ExportModel.Tile.title(preset)) }
        let asItIs = first?.changed == false && first?.gone == false
        check("an agent's export is in Recent exports with its preset, and is the cut as it is", listed && asItIs, "\(String(describing: first))")
        check("an agent's export does not ask the person for notices", Notices.asked == asked, "\(Notices.asked)")
        let kept = ExportBook(directory: runtime.editor.settings.directory).recent(of: project?.id.raw ?? "")
        check("recent exports are in the settings folder for the next session", kept.first?.path == file.path, "\(kept.count)")

        // Another version with a cut of its own: that film was not exported yet.
        await perform([AddVersion(), SetTrack(id: track.id, muted: !track.muted)], in: openSession)
        let other = await until { form.current?.path != file.path && form.recent.first?.changed == false }
        _ = try await call("history.undo", [:])
        let back = await until { form.current?.path == file.path }
        check("the film to send to a phone is the one of the open version", other && back, "\(other) \(back)")

        // The file in the hand.
        func grip() -> FileGrip? { sharePlace.view.allSubviews.compactMap { $0 as? FileGrip }.first { $0.file.path == file.path } }
        _ = await until { grip() != nil }
        if let g = grip() {
            let mid = NSPoint(x: g.bounds.midX, y: g.bounds.midY)
            hand(.leftMouseDown, mid, in: g); hand(.leftMouseUp, mid, in: g)
            let single = did
            hand(.leftMouseDown, mid, in: g, clicks: 2); hand(.leftMouseUp, mid, in: g, clicks: 2)
            _ = await until { !did.isEmpty }
            check("a double-click opens the finished file, a single one does not", single.isEmpty && did == ["open Ridge.mp4"], "\(single) \(did)")
            g.testBoard = board
            board.clearContents()
            hand(.leftMouseDown, mid, in: g)
            hand(.leftMouseDragged, NSPoint(x: mid.x + 2, y: mid.y), in: g)
            try? await Task.sleep(for: .milliseconds(200))
            let still = board.pasteboardItems?.isEmpty != false
            hand(.leftMouseDragged, NSPoint(x: mid.x + 30, y: mid.y), in: g)
            hand(.leftMouseUp, NSPoint(x: mid.x + 30, y: mid.y), in: g)
            _ = await until { board.pasteboardItems?.isEmpty == false }
            let dragged = (board.readObjects(forClasses: [NSURL.self]) as? [URL])?.map(\.path)
            check("the finished file drags out as a file, and a click that shakes does not", still && dragged == [file.path], "\(still) \(dragged ?? [])")
            g.testBoard = nil
            did = []
            let menu = g.menu(for: mouse(.rightMouseDown, mid, in: g)), titles = menu?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
            board.clearContents()
            for i in 0..<(menu?.items.count ?? 0) where i < 5 { menu?.performActionForItem(at: i) }
            _ = await until { board.pasteboardItems?.isEmpty == false }
            check("the menu of a finished file opens, looks, shows, shares and copies it", titles == ["Open", "Quick Look", "Show in Finder", "Share…", "Copy", "Verify File"]
                  && did == ["open", "look", "reveal", "share"].map { "\($0) Ridge.mp4" } && (board.readObjects(forClasses: [NSURL.self]) as? [URL])?.map(\.path) == [file.path], "\(titles) \(did)")
            did = []
            hand(.leftMouseDown, mid, in: g); hand(.leftMouseUp, mid, in: g)
            await Hands.press("space")
            await Hands.press("return")
            board.clearContents()
            NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
            _ = await until { board.pasteboardItems?.isEmpty == false }
            check("Space looks at the chosen file, Return opens it and Copy copies it, and the film stays still", did == ["look Ridge.mp4", "open Ridge.mp4"] && !runtime.player.isPlaying
                  && board.pasteboardItems?.count == 1, "\(did) playing \(runtime.player.isPlaying)")
        } else { check("the finished file has a row to take it by", false, "") }
        did = []
        await press("Share…") { !did.isEmpty }
        check("Share… offers the system's picker for that file", did == ["share Ridge.mp4"], "\(did)")
        await press("Play") { self.films().contains { $0.window !== window && $0.window != nil } }
        let playing = await until(5) { self.films().contains { $0.window !== window && $0.path.hasPrefix(file.path) && ($0.player?.currentTime().seconds ?? 0) > 0.1 } }
        check("Play beside a recent export plays the finished file", playing, "\(films().map(\.path))")
        NSApp.windows.first { $0 !== window && $0.parent === window }?.close()
        _ = await until { !self.films().contains { $0.window !== window && $0.window?.isVisible == true } }

        // A draft with it, then another cut.
        for a in app.accounts.list { try await app.accounts.accounts.setAgentRule(a.id, AgentRule(posts: .afterLook, upTo: .public, perDay: 50)) }
        app.accounts.reload()
        sharePlace.pretend = { ($0.isActive, $0.isKey) = (true, true) }
        posting.onlooker.pretendedInput = .distantPast
        func draft(_ title: String) -> String {
            posting.new([file.path])
            posting.draft?.title = title
            posting.draft?.parts = [Part(platform: .youtube, account: app.accounts.list.first { $0.platform == .youtube }?.id, file: file.path)]
            drafts.append(posting.draft?.id ?? "")
            return drafts.last!
        }
        func seen(_ id: String) -> Bool { (try? posting.poster.book.post(id)).map(posting.onlooker.has) ?? false }
        func look() async {
            try? await Task.sleep(for: .milliseconds(1500))
            posting.onlooker.pretendedInput = Date()
            _ = await until(4) { seen(posting.draft?.id ?? "") }
        }
        let id = draft("The ridge")
        go(to: .share, tab: "Post")
        _ = await until(5) { posting.files.first?.fingerprint.isEmpty == false && posting.draft?.parts.first?.fingerprint != nil }
        posting.flush()
        let player = await until { self.films().contains { $0.window === window && $0.path.hasPrefix(file.path) && $0.controlsStyle == .inline } }
        if let f = films().first(where: { $0.window === window }) { hand(.leftMouseDown, NSPoint(x: f.bounds.midX, y: f.bounds.midY), in: f); hand(.leftMouseUp, NSPoint(x: f.bounds.midX, y: f.bounds.midY), in: f) }
        let plays = await until(5) { (self.films().first { $0.window === window }?.player?.currentTime().seconds ?? 0) > 0.1 }
        check("the draft's pane has the finished film with its controls, and a click plays it", player && plays, "\(player) \(plays)")
        films().forEach { $0.player?.pause() }
        let line = "The film changed after this export."
        await look()
        check("a draft with the cut as it is says nothing about it and can be looked at", seen(id) && posting.cuts.changed.isEmpty && !says(line), "seen \(seen(id)) \(posting.cuts.changed.keys)")
        let went = says("Go to draft")
        go(to: .share, tab: "Export")
        let offered = await until { self.says("Go to draft") }
        await press("Go to draft") { self.sharePlace.tab == "Post" }
        check("a recent export that a draft holds goes to that draft", !went && offered && sharePlace.tab == "Post" && posting.draft?.id == id, "\(offered) \(sharePlace.tab)")

        await perform([SetTrack(id: track.id, muted: !track.muted)], in: openSession)
        let told = await until(5) { self.says(line) }
        check("a cut after the export is said in the draft that holds it, and posting stays allowed", told && posting.cuts.changed[file.path]?.path == file.path && posting.ready, "\(told) \(posting.hurdle ?? "ready")")
        posting.askToSend()
        _ = await until(5) { window.attachedSheet != nil }
        let sheet = window.attachedSheet, inSheet = await until { sheet.map { self.says(line, in: $0) } == true }
        check("the last question says it too, above its buttons", inSheet, "")

        // Made again from there: a file beside the old one, the same preset, this draft, and a new look.
        let old = posting.draft?.parts.first?.fingerprint, askedBefore = Notices.asked, next = folder.appendingPathComponent("Ridge 2.mp4")
        form.draft = true
        var asks = false
        await press("Update video", in: sheet) { posting.confirming == nil }
        let waits = await until(5) { asks = asks || (window.attachedSheet != nil && window.attachedSheet !== sheet); return posting.hurdle == "Waiting for the export" }, unseen = !seen(id)
        check("Update video asks nothing, closes the question, and the draft waits for the film unseen", waits && unseen && !asks, "\(waits) \(unseen) \(asks) \(form.refused)")
        check("an export by the person's own hand asks for notices", Notices.asked == askedBefore + 1, "\(Notices.asked - askedBefore)")
        posting.onlooker.pretendedInput = Date()
        _ = await until(180) { posting.wait == nil && form.progress == nil && posting.ready }
        let part = posting.draft?.parts.first, print = part?.fingerprint ?? "", now = try? Editor.mark(next)
        check("the same draft gets the new film, made from the originals", posting.draft?.id == id && part?.file == next.path && print == now && form.recent.first?.path == next.path, "\(part?.file ?? "") \(print)")
        check("B6 the old film stays where it was, as it was", (try? Editor.mark(file)) == old && form.recent.contains { $0.path == file.path && !$0.gone }, "\(old ?? "none")")
        posting.onlooker.pretendedInput = .distantPast
        try? await Task.sleep(for: .seconds(3))
        let again = !seen(id)
        await look()
        check("the new film needs a look of its own", again && seen(id), "\(again) \(seen(id))")
        let quiet = await until(5) { !self.says(line) }
        check("the line goes once the draft has the cut as it is", quiet && posting.cuts.changed.isEmpty, "\(posting.cuts.changed.keys)")
        try await testExportAgain(check, of: file, in: folder)
        posting.open(id)

        // Elsewhere while one is through.
        ExportNews.away = { true }
        let said = Notices.said.count
        let about = JSONValue.object(["path": .string(file.path), "projectId": .string(project?.id.raw ?? ""), "project": .string("Ridge")])
        let mark = (try? Editor.mark(file)) ?? ""
        let broken = await runtime.jobs.start("export", about: about) { _ in throw EditorError(.io, "No space left on device") }
        _ = try? await runtime.jobs.wait(broken, timeout: 5)
        let done = await runtime.jobs.start("export", about: about) { _ in .object(["path": .string(file.path), "mark": .string(mark)]) }
        _ = try? await runtime.jobs.wait(done, timeout: 5)
        _ = await until(5) { Notices.said.count >= said + 2 }
        try? await Task.sleep(for: .milliseconds(1200))
        let notes = Notices.said.dropFirst(said), titles = Set(notes.map(\.content.title))
        let wanted: Set<String> = ["Ridge.mp4 is exported", "The export failed"], why = notes.contains { $0.content.body.contains("space") }
        check("the Mac says once that an export is done or failed while the person is elsewhere", notes.count == 2 && titles == wanted && why, "\(titles.sorted())")
        ExportNews.away = { false }
        let third = await runtime.jobs.start("export", about: about) { _ in .object(["path": .string(file.path), "mark": .string(mark)]) }
        _ = try? await runtime.jobs.wait(third, timeout: 5)
        try? await Task.sleep(for: .milliseconds(1500))
        check("nothing of the kind while Bombilla is in front", Notices.said.count == said + 2, "\(Notices.said.count - said)")
        go(to: .edit)
        if let n = notes.last { Notices.click(n) }
        check("a click on that notice opens Share on Export", here == .share && sharePlace.tab == "Export", "\(here) \(sharePlace.tab)")
        // The same film once another one is open, or none.
        go(to: .edit)
        did = []
        func elsewhere(_ job: JobCenter.Info) async -> (said: Bool, sheet: NSWindow?) {
            showExported(ExportNews.about(job).merging(["projectId": "project_other", "project": "Other film"]) { $1 })
            _ = await until(3) { window.attachedSheet != nil }
            let words = window.attachedSheet?.contentView?.allSubviews.compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: " ") ?? ""
            return (words.contains("Ridge.mp4") && words.contains("Other film"), window.attachedSheet)
        }
        if let job = try? await runtime.jobs.info(done) {
            let (named, sheet) = await elsewhere(job)
            sheet?.contentView?.allSubviews.compactMap { $0 as? NSButton }.first { $0.title == "Show in Finder" }?.performClick(nil)
            _ = await until(3) { !did.isEmpty && window.attachedSheet == nil }
            check("S5 a notice about another project names its film, shows its file and leaves the open project alone", named && did == ["reveal Ridge.mp4"] && here == .edit, "\(named) \(did) \(here)")
        }
        go(to: .share, tab: "Export")

        // Gone.
        await form.loadRecent()
        let last = form.recent.first { !$0.gone && $0.path.hasPrefix(folder.path) }?.path ?? file.path
        try? FileManager.default.removeItem(atPath: last)
        await form.loadRecent()
        let gone = await until { self.says("The file is gone. It was moved, replaced or deleted.") }
        check("a recent export whose file is gone says so", gone && form.recent.first { $0.path == last }?.gone == true, "\((last as NSString).lastPathComponent)")

        // The way back from Accounts, for a draft that waits for one.
        if let account = app.accounts.list.first(where: { $0.platform == .youtube }) {
            app.accounts.signOut(account)
            _ = await until(5) { !app.accounts.list.contains { $0.id == account.id } }
            posting.open(id)
            posting.draft?.parts[0].account = nil
            posting.draft?.parts.append(Part(platform: .instagram, account: "gone", file: file.path))
            posting.flush()
            go(to: .share, tab: "Post")
            go(to: .share, tab: "Accounts")
            let none = !says("Back to draft")
            app.accounts.connect(.youtube)
            let back = await until(8) { self.says("Back to draft") }
            await press("Back to draft") { self.sharePlace.tab == "Post" }
            let new = app.accounts.list.first { $0.platform == .youtube }?.id
            let account = posting.draft?.parts.first?.account, there = sharePlace.tab == "Post" && posting.draft?.id == id
            check("connecting leads back to the draft, which has the account", none && back && there && new != nil && account == new, "\(none) \(back) \(sharePlace.tab) \(account ?? "none") sheet \(window.attachedSheet != nil) visitor \(app.accounts.visitor ?? "none") at \(String(describing: place("Back to draft"))) in \(window.frame) here \(here)")
            check("S7 what goes to another platform keeps its account", posting.draft?.parts.last?.account == "gone", "\(posting.draft?.parts.last?.account ?? "none")")
            go(to: .share, tab: "Export")
            go(to: .share, tab: "Accounts")
            app.accounts.connect(.youtube)
            let start = await until(8) { self.says("Start a draft") }, wrong = says("Back to draft")
            if let a = app.accounts.connected[.youtube] { app.accounts.signOut(a) }
            let cleared = await until(5) { !self.says("Start a draft") }
            check("S7 from elsewhere it offers a new draft, and signing out takes the offer back", start && !wrong && cleared, "\(start) \(wrong) \(cleared)")
            app.accounts.connect(.youtube)
            _ = await until(8) { app.accounts.list.contains { $0.platform == .youtube } }
        }

        // Nothing there yet: the film, a word, a button.
        for d in drafts { _ = try? await call("post.discard", ["id": .string(d)]) }
        posting.turn(to: .queue)
        go(to: .share, tab: "Queue")
        let empty = await until(5) { form.frame != nil && self.says("No posts queued") }
        let words = place("No posts queued").map { window.convertFromScreen($0) }, area = sharePlace.posts.convert(sharePlace.posts.bounds, to: nil)
        check("an empty Queue shows the film and its words in the middle of the page", empty && words.map { abs($0.midY - area.midY) < 90 && $0.minX > area.midX - 260 } == true, "\(empty) \(String(describing: words)) in \(area)")
        var sent = Part(platform: .youtube, file: "a")
        (sent.state, sent.privacy) = (.posted, nil)
        check("a sent post without an audience says so", sent.sentAudience == "Audience not known" && Part(platform: .youtube, file: "a").sentAudience == nil, "")

        await perform([SetTrack(id: track.id, muted: track.muted)], in: openSession)
        form.draft = wasDraft
        sharePlace.pretend = nil
        posting.onlooker.pretendedInput = nil
        for a in app.accounts.list { try await app.accounts.accounts.setAgentRule(a.id, AgentRule()) }
        window.setFrame(before, display: true)
        go(to: .edit)
        #endif
    }

    #if DEBUG
    func films() -> [FilmPlayer] { NSApp.windows.compactMap(\.contentView).flatMap(\.allSubviews).compactMap { $0 as? FilmPlayer } }

    /// SwiftUI tells what stands on a page only once somebody asks from outside, as VoiceOver does.
    func listen() async {
        _ = await Task.detached { () -> Bool in
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as CFString, &windows) == .success
        }.value
    }

    /// Where something stands on the page or in a sheet, by its words, on the screen.
    func place(_ words: String, in other: NSWindow? = nil) -> NSRect? {
        func find(_ e: NSObject, _ depth: Int) -> NSRect? {
            guard depth < 60, (e as? NSView)?.isHiddenOrHasHiddenAncestor != true else { return nil }
            // Its elements answer by name and are of no public type.
            func ask(_ key: String) -> Any? { e.responds(to: Selector((key))) ? e.value(forKey: key) : nil }
            if [ask("accessibilityLabel"), ask("accessibilityTitle"), ask("accessibilityValue")].contains(where: { $0 as? String == words }) {
                return (ask("accessibilityFrame") as? NSValue)?.rectValue
            }
            for c in ask("accessibilityChildren") as? [NSObject] ?? [] { if let f = find(c, depth + 1) { return f } }
            return nil
        }
        return find(other?.contentView ?? sharePlace.view, 0)
    }
    func says(_ words: String, in other: NSWindow? = nil) -> Bool { place(words, in: other) != nil }

    /// A click on a button by its words, with the events of a mouse, until `done` holds. Another app can
    /// come to the front at any moment, and a click then only brings this one back.
    func press(_ words: String, in other: NSWindow? = nil, until done: () -> Bool) async {
        for _ in 0..<6 {
            _ = await until { self.says(words, in: other) }
            if other == nil { comeForward() }
            guard let w = other ?? window, let at = place(words, in: other), !at.isEmpty else { return }
            let p = w.convertPoint(fromScreen: NSPoint(x: at.midX, y: at.midY))
            func event(_ t: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseUp ? 0 : 1)!
            }
            NSApp.postEvent(event(.leftMouseUp), atStart: false)
            w.sendEvent(event(.leftMouseDown))
            if await until(1.5, done) { return }
        }
    }
    #endif
}
