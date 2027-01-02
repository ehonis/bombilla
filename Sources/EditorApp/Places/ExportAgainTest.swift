import AppKit
import EditorCore
import EditorKit
import MediaEngine
import Posting

/// The self-test's part on a film that is made again: where it goes, for whom, and what stays as it
/// was. The exports are stood in for, so the test ends each one when and as it wants.
extension MainWindowController {
    func testExportAgain(_ check: (String, Bool, String) -> Void, of film: URL, in folder: URL) async throws {
        #if DEBUG
        guard let app = NSApp.delegate as? AppDelegate, let posting = app.posting, window != nil, let home = project, let session = openSession,
              let account = app.accounts.list.first(where: { $0.platform == .youtube })?.id, let track = home.tracks.first(where: { $0.kind == .main }) else { return }
        let form = sharePlace.form, books = posting.poster.book, exports = ExportBook(directory: runtime.editor.settings.directory), fm = FileManager.default
        let desk = ExportDesk(), jobs = runtime.jobs
        exportStandIn = { [weak self] args in
            // Right before the cut is taken.
            await desk.before?()
            guard let self else { throw EditorError(.conflict, "no window") }
            let now = await (try runtime.editor.requireSession()).project
            try EditContext.current.check?(now, runtime.editor.settings.current.exportPresets[args["preset"]?.stringValue ?? ""])
            let to = URL(fileURLWithPath: args["path"]?.stringValue ?? "")
            desk.started.append(args)
            desk.end = nil
            let id = await jobs.start("export") { ctx in
                while await desk.end == nil { try ctx.checkCancelled(); try await Task.sleep(for: .milliseconds(20)) }
                if await desk.end == "failed" { throw EditorError(.io, "No space left on device") }
                try FileManager.default.copyItem(at: film, to: to)
                let mark = try Editor.mark(to), digest = try now.renderDigest()
                let r = ExportRecord(project: now, package: session.url, path: to.path, preset: "reel", format: nil, digest: await desk.digest ?? digest, fingerprint: try Editor.fingerprint(to), mark: mark)
                if await desk.remembers { try exports.add(r) }
                try await desk.after?(to)
                return .object(["path": .string(to.path), "mark": .string(mark), "renderDigest": .string(digest)])
            }
            return .object(["jobId": .string(id)])
        }
        defer { exportStandIn = nil }

        var made: [String] = [], count = 0
        /// A draft with a film of its own.
        func draft(_ name: String, queued: Bool = false) throws -> (id: String, record: ExportRecord, old: URL, mark: String) {
            count += 1
            let old = folder.appendingPathComponent("\(name) \(UUID().uuidString.prefix(6)).mp4")
            try fm.copyItem(at: film, to: old)
            let mark = try Editor.mark(old), now = project ?? home
            let r = ExportRecord(project: now, package: session.url, path: old.path, preset: form.recent.first?.record.preset ?? "reel", format: nil, digest: try now.renderDigest(), fingerprint: try Editor.fingerprint(old), mark: mark)
            try exports.add(r)
            var p = Post(title: name)
            p.parts = [Part(platform: .youtube, account: account, file: old.path)]
            p.parts[0].fingerprint = mark
            if queued { p.queue = books.end }
            try books.save(draft: p)
            made.append(p.id)
            return (p.id, r, old, mark)
        }
        func stored(_ id: String) -> Part? { (try? books.post(id))?.parts.first }
        /// Makes the film again and waits until that runs.
        func again(_ d: (id: String, record: ExportRecord, old: URL, mark: String)) async -> Bool {
            let n = desk.started.count
            _ = await until(5) { form.canExportAgain }
            form.again(d.record, into: d.id, over: d.old.path)
            // Stop needs the job's id, which is there a moment after the start.
            return await until(5) { desk.started.count > n && posting.wait?.runs == true && self.isExporting }
        }
        func end(_ how: String) async -> Bool {
            if how == "stopped" { form.stop() } else { desk.end = how }
            return await until(8) { posting.wait == nil && !form.isBusy }
        }
        func next(_ u: URL) -> String { u.deletingPathExtension().path + " 2.mp4" }

        // Always from the originals, beside the old file, whatever the form is set to.
        form.draft = true
        go(to: .share, tab: "Post")
        var d = try draft("Quality")
        posting.open(d.id)
        var ran = await again(d)
        var args = desk.started.last ?? [:]
        check("B2 the form's switch for small previews does not reach a film that is made again", ran && args["draft"] == .bool(false) && args["overwrite"] == .bool(false) && args["path"]?.stringValue == next(d.old), "\(ran) \(args) \(form.refused)")
        var ended = await end("done")
        check("B6 the post gets the new film and the old file is not touched", ended && stored(d.id)?.file == next(d.old) && (try? Editor.mark(d.old)) == d.mark, "\(ended) \(stored(d.id)?.file ?? "none")")
        // A Mac that is not set up any more is no matter while the originals are here.
        d = try draft("Mac")
        d.record.on = "A Mac that left"
        ran = await again(d)
        args = desk.started.last ?? [:]
        check("B2 a Mac that was removed is no problem when the originals are here", ran && args["on"] == nil, "\(ran) \(args) \(form.refused)")
        _ = await end("stopped")
        // The originals are gone, and that Mac too.
        if let original = home.mediaOnTimeline.first(where: { Previews.fits($0) })?.path {
            d.record.on = "A Mac that left"
            posting.open(d.id)
            posting.onlooker.pretendedInput = .distantPast
            try? await Task.sleep(for: .milliseconds(1500))
            posting.onlooker.pretendedInput = Date()
            let has = await until(5) { (try? books.post(d.id)).map(posting.onlooker.has) == true }, n = desk.started.count
            Disks.leaving(original)
            form.again(d.record, into: d.id, over: d.old.path)
            let told = await until(8) { form.refused[d.record.id] != nil }
            Disks.stayed(original)
            let kept = (try? books.post(d.id)).map(posting.onlooker.has) == true, why = form.refused[d.record.id] ?? ""
            check("B2 without the originals it says what to connect, and nothing is started, waits or is forgotten", has && told && why.contains("Connect") && why.contains("A Mac that left") && desk.started.count == n && posting.wait == nil && kept, "\(has) \(why) \(desk.started.count - n) \(kept)")
            try await deaf(check, d.record, into: d.id, original, folder) { desk.started.count }
        }

        // Another project, or none, while the film is made.
        let other = folder.appendingPathComponent("Other.bombilla").path
        _ = try await call("project.create", ["path": .string(other), "name": .string("Other"), "preset": .string("reel")])
        _ = await until(5) { self.project?.name == "Other" }
        func goHome() async {
            _ = try? await call("project.open", ["path": .string(session.url.path)])
            _ = await until(10) { self.project?.id == home.id && form.canExportAgain }
            // The window can come back in another place, where the post is out of sight and not read.
            go(to: .share, tab: "Post")
        }
        await goHome()
        for (route, leave) in [("switching by hand", { await self.runTool("project.open", .object(["path": .string(other)])) }),
                               ("an agent opening another project", { _ = try? await self.call("project.open", ["path": .string(other)]) }),
                               ("closing the project", { _ = try? await self.call("project.close", [:]) })] as [(String, () async -> Void)] {
            for how in ["done", "failed", "stopped"] {
                let d = try draft("Wait")
                posting.open(d.id)
                let ran = await again(d)
                await leave()
                let left = await until(8) { self.project?.id != home.id }
                try? await Task.sleep(for: .milliseconds(300))
                let holds = posting.waits(d.id) && posting.wait?.runs == true && posting.hurdle == "Waiting for the export"
                let ended = await end(how), part = stored(d.id)
                let right = part?.file == (how == "done" ? next(d.old) : d.old.path) && (how == "done") == (part?.fingerprint != d.mark)
                let says = (posting.draftProblem != nil) == (how == "failed")
                await goHome()
                // The page reads the video once it is back.
                let back = await until(5) { self.project?.id == home.id && posting.wait == nil && posting.ready && stored(d.id) == part }
                check("B4 \(route) while a film is made again, then \(how): the draft waits, and has the right film", ran && left && holds && ended && right && says && back, "ran \(ran) left \(left) holds \(holds) ended \(ended) right \(right) says \(says) back \(back) \(posting.hurdle ?? "")")
            }
        }

        // The draft is another one by the time the film is there.
        d = try draft("Discarded")
        posting.open(d.id)
        ran = await again(d)
        try books.discard(d.id)
        ended = await end("done")
        posting.flush()
        let message = message?.0 ?? ""
        check("B5 a draft that was discarded meanwhile stays discarded, and the person is told where the film is", ran && ended && stored(d.id) == nil && message.contains((next(d.old) as NSString).lastPathComponent), "\(ran) \(ended) \(message)")
        // Another one right after it: nothing of the first is left over.
        d = try draft("After it")
        posting.open(d.id)
        ran = await again(d)
        ended = await end("done")
        check("B5 the next film goes to its own draft", ran && ended && stored(d.id)?.file == next(d.old), "\(stored(d.id)?.file ?? "none")")
        let second = try exports.recent(of: home.id.raw).first.map { r in (id: d.id, record: r, old: URL(fileURLWithPath: r.path), mark: try Editor.mark(URL(fileURLWithPath: r.path))) }
        if let second {
            ran = await again(second)
            ended = await end("done")
            let third = d.old.deletingPathExtension().path + " 3.mp4"
            check("B6 made a third time it is called 3, not 2 2", ran && ended && stored(d.id)?.file == third, "\(stored(d.id)?.file ?? "none")")
        }
        d = try draft("Changed")
        posting.open(d.id)
        ran = await again(d)
        try books.edit(draft: d.id) { $0.caption = "from an agent" }
        ended = await end("done")
        check("B5 what an agent wrote meanwhile stays, with the new film", ran && ended && (try? books.post(d.id))?.caption == "from an agent" && stored(d.id)?.file == next(d.old) && posting.draft?.caption == "from an agent", "\((try? books.post(d.id))?.caption ?? "none") \(posting.draft?.caption ?? "none")")
        d = try draft("Typing")
        posting.open(d.id)
        _ = await until(5) { !posting.files.isEmpty }
        ran = await again(d)
        _ = await until(5) {
            // Typed right before the film is there.
            posting.draft?.caption = "still being typed \(Date().timeIntervalSince1970)"
            desk.end = "done"
            return posting.wait == nil
        }
        let typed = posting.draft?.caption
        posting.flush()
        check("B5 what the person was typing stays, with the new film", ran && typed?.hasPrefix("still") == true && (try? books.post(d.id))?.caption == typed && stored(d.id)?.file == next(d.old), "\(typed ?? "none") \(stored(d.id)?.file ?? "")")
        d = try draft("Taken out")
        posting.open(d.id)
        ran = await again(d)
        try books.edit(draft: d.id) { ($0.parts[0].file, $0.parts[0].fingerprint) = (film.path, nil) }
        ended = await end("done")
        check("B5 a draft that has another video by then keeps it", ran && ended && stored(d.id)?.file == film.path, "\(stored(d.id)?.file ?? "none")")
        d = try draft("Locked")
        posting.open(d.id)
        ran = await again(d)
        let posts = runtime.editor.settings.directory.appendingPathComponent("posts").path
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: posts)
        ended = await end("done")
        let failed = posting.draft?.parts.first?.file == d.old.path && posting.draftProblem != nil
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: posts)
        check("B5 a film that cannot be written into the draft is not said to be there", ran && ended && failed && stored(d.id)?.file == d.old.path, "\(ended) \(posting.draft?.parts.first?.file ?? "") \(posting.draftProblem?.remedy ?? "none")")

        // In the queue and out of sight it is not taken as seen.
        d = try draft("Queued", queued: true)
        posting.openQueue()
        posting.open(d.id)
        ran = await again(d)
        go(to: .edit)
        ended = await end("done")
        try? await Task.sleep(for: .milliseconds(1000))
        check("B5 a queued draft that is not on screen keeps the mark of the old film", ran && ended && stored(d.id)?.file == next(d.old) && stored(d.id)?.fingerprint == d.mark, "\(ended) \(stored(d.id)?.fingerprint ?? "none")")
        go(to: .share, tab: "Queue")
        posting.openQueue()
        let q = { posting.queue.first { $0.id == d.id } }
        let asks = await until(5) { q().map { posting.hurdle($0, in: posting.queue) } == "Click Edit to review the new export" }
        check("U4 the queue asks for a look at the new film, and not as a fault", asks && q().map(posting.isCalm) == true, "\(q().flatMap { posting.hurdle($0, in: posting.queue) } ?? "none")")
        posting.open(d.id)
        let marked = await until(5) { stored(d.id)?.fingerprint == (try? Editor.mark(URL(fileURLWithPath: next(d.old)))) }
        check("B5 opened by the person, it has the mark of the new film", marked, stored(d.id)?.fingerprint ?? "none")

        // Only the film of this version, of this project.
        d = try draft("Version")
        posting.open(d.id)
        ran = await again(d)
        desk.digest = "of another cut"
        ended = await end("done")
        desk.digest = nil
        check("B7 a film of another cut does not get into the post", ran && ended && stored(d.id)?.file == d.old.path, "\(stored(d.id)?.file ?? "none")")
        var gone = d.record
        gone.version = "version_removed"
        let n = desk.started.count
        form.again(gone, into: d.id, over: d.old.path)
        check("B7 a version that was removed is not made from another one", form.whyNotAgain(gone)?.contains("removed") == true && !form.isBusy && desk.started.count == n, form.whyNotAgain(gone) ?? "nothing")
        var copied = d.record
        let original = folder.appendingPathComponent("Original.bombilla")
        try fm.copyItem(at: session.url, to: original)
        copied.package = original.path
        form.again(copied, into: d.id, over: d.old.path)
        _ = await until(5) { form.refused[copied.id] != nil }
        check("B7 a copy of the project does not take the original's place", form.refused[copied.id]?.contains("Original.bombilla") == true && desk.started.count == n && posting.wait == nil, form.refused[copied.id] ?? "nothing")
        form.hold = { await self.perform([AddVersion(name: "Meanwhile")], in: self.openSession) }
        form.again(d.record, into: d.id, over: d.old.path)
        _ = await until(5) { !form.checking && self.project?.versions.isEmpty == false }
        try? await Task.sleep(for: .milliseconds(300))
        form.hold = nil
        check("B7 another version that comes up before the export starts stops it", desk.started.count == n && posting.wait == nil && stored(d.id)?.file == d.old.path, "\(desk.started.count - n)")
        _ = try await call("history.undo", [:])
        _ = await until(5) { self.project?.versions.isEmpty == true }

        // B7c: an id can be used again, and then it names another film.
        let chosen = EntityID("version_chosen")
        func twice() async { _ = try? await call("history.undo", [:]); await perform([AddVersion(name: "Different", id: chosen)], in: openSession) }
        await perform([AddVersion(id: chosen)], in: openSession)
        _ = await until(5) { self.project?.version == chosen }
        d = try draft("Used twice")
        posting.open(d.id)
        let its = form.whyNotAgain(d.record) == nil, runs = desk.started.count
        desk.before = twice
        _ = await until(5) { form.canExportAgain }
        form.again(d.record, into: d.id, over: d.old.path)
        _ = await until(8) { !form.checking && !form.isBusy && posting.wait == nil }
        desk.before = nil
        check("B7c a later version with the same id stops a film by the time the export takes the cut", its && project?.version == chosen && desk.started.count == runs && stored(d.id)?.file == d.old.path && posting.draftProblem != nil, "its own \(its) \(desk.started.count - runs) \(stored(d.id)?.file ?? "none")")
        if form.isBusy { _ = await end("stopped") }
        d = try draft("Used twice before")
        posting.open(d.id)
        await twice()
        _ = await until(5) { form.canExportAgain }
        form.again(d.record, into: d.id, over: d.old.path)
        check("B7c neither is it offered there, nor started by a click", form.whyNotAgain(d.record)?.contains("removed") == true && !form.isBusy && !form.checking && desk.started.count == runs, form.whyNotAgain(d.record) ?? "offered")
        _ = await until(8) { !form.checking }
        if form.isBusy { _ = await end("stopped") }
        _ = try await call("history.undo", [:])
        _ = await until(5) { self.project?.versions.isEmpty == true }

        // Nothing but the film the job made, of the cut it was asked for, and only for the draft that waits for it.
        d = try draft("Swapped late")
        posting.open(d.id)
        ran = await again(d)
        desk.after = { u in try FileManager.default.removeItem(at: u); try FileManager.default.copyItem(at: film, to: u) }
        ended = await end("done")
        desk.after = nil
        check("B7b a file that takes the film's place right after the export does not get into the post", ran && ended && stored(d.id)?.file == d.old.path, "\(stored(d.id)?.file ?? "none")")
        desk.after = { u in try FileManager.default.removeItem(at: u); try FileManager.default.copyItem(at: film, to: u) }
        desk.remembers = false
        d = try draft("Swapped and not listed")
        posting.open(d.id)
        ran = await again(d)
        ended = await end("done")
        desk.after = nil
        check("B7b neither when the list does not know the film", ran && ended && stored(d.id)?.file == d.old.path, "\(stored(d.id)?.file ?? "none")")
        d = try draft("Not listed")
        posting.open(d.id)
        ran = await again(d)
        ended = await end("done")
        desk.remembers = true
        check("B7b a film that could not be listed gets into its post", ran && ended && stored(d.id)?.file == next(d.old), "\(stored(d.id)?.file ?? "none")")
        posting.new()
        posting.draft?.title = "Waits"
        posting.flush()
        let waiting = posting.draft?.id ?? ""
        made.append(waiting)
        posting.waitForExport()
        d = try draft("Another row")
        let rows = desk.started.count
        form.again(d.record, into: nil, over: d.old.path)
        _ = await until(5) { desk.started.count > rows }
        desk.end = "done"
        _ = await until(8) { !form.isBusy && form.end == .done(next(d.old)) }
        check("S11 a row's film that is made again does not fill a draft that waits for another", (try? books.post(waiting))?.parts.allSatisfy(\.file.isEmpty) == true && posting.waits(waiting) && form.end == .done(next(d.old)), "\((try? books.post(waiting))?.parts.map(\.file) ?? []) \(String(describing: form.end))")
        posting.stopWaiting()
        let settings = runtime.editor.settings, kept = settings.current.exportPresets[d.record.preset ?? "reel"]
        for (what, change, back) in [
            ("version", { await self.perform([AddVersion(name: "Late")], in: self.openSession) }, { _ = try? await self.call("history.undo", [:]) }),
            ("preset", { try? settings.update { $0.exportPresets[d.record.preset ?? "reel"]?.videoBitrateMbps = 3 } }, { try? settings.update { $0.exportPresets[d.record.preset ?? "reel"] = kept } }),
            ("project", { _ = try? await self.call("project.open", ["path": .string(other)]) }, { await goHome() }),
        ] as [(String, () async -> Void, () async -> Void)] {
            d = try draft("Late")
            posting.open(d.id)
            _ = await until(5) { form.canExportAgain }
            let n = desk.started.count
            desk.before = change
            form.again(d.record, into: d.id, over: d.old.path)
            _ = await until(8) { !form.checking && !form.isBusy && posting.wait == nil }
            desk.before = nil
            let same = desk.started.count == n && stored(d.id)?.file == d.old.path && !fm.fileExists(atPath: next(d.old)), told = posting.draftProblem != nil
            // One that ran all the same is nothing for the checks after this.
            if form.isBusy { _ = await end("stopped") }
            await back()
            _ = await until(8) { self.project?.id == home.id && self.project?.versions.isEmpty == true }
            check("S10 another \(what) by the time the export takes the cut stops it, and that is said", same && told, "\(desk.started.count - n) \(stored(d.id)?.file ?? "none") \(told)")
        }
        try await others(check, film, folder)
        try await replaced(check, film, folder)
        try await undecided(check, film, folder)
        try await silent(check, film, folder)
        await sheets(check, film)
        try await connecting(check, film, folder)

        try await swapped(check, film, folder)
        try await playing(check)
        await playingTakes(check)
        for id in made { try? books.discard(id) }
        try await steady(check, draft: { try draft($0, queued: $1).id }, track: track)
        for id in made { try? books.discard(id) }
        form.draft = false
        #endif
    }
}

#if DEBUG
/// What the stand-in exports were asked for, and how the one that runs ends.
@MainActor private final class ExportDesk {
    var started: [[String: JSONValue]] = []
    var end: String?
    /// What the list says of the film, when not what the job does, and whether it is listed at all.
    var digest: String?
    var remembers = true
    /// Right before the export takes the cut, and right after its file is there.
    var before: (() async -> Void)?
    var after: (@Sendable (URL) throws -> Void)?
}

private extension MainWindowController {
    /// Another file at the place of a finished film: nobody gets it for the film.
    func swapped(_ check: (String, Bool, String) -> Void, _ film: URL, _ folder: URL) async throws {
        guard let app = NSApp.delegate as? AppDelegate, let posting = app.posting, let window, let home = project else { return }
        let form = sharePlace.form, book = ExportBook(directory: runtime.editor.settings.directory), fm = FileManager.default
        let u = folder.appendingPathComponent("Swapped.mp4"), stands = FinishedFile.instead
        var did: [String] = []
        FinishedFile.instead = { what, _ in did.append(what) }
        defer { FinishedFile.instead = stands }
        func grip() -> FileGrip? { sharePlace.view.allSubviews.compactMap { $0 as? FileGrip }.first { $0.file.path == u.path } }
        func list() throws {
            try? fm.removeItem(at: u)
            try fm.copyItem(at: film, to: u)
            try book.add(ExportRecord(project: home, package: openSession?.url, path: u.path, preset: "reel", format: nil, digest: try home.renderDigest(), fingerprint: try Editor.fingerprint(u), mark: try Editor.mark(u)))
        }
        func swap() throws { try fm.removeItem(at: u); try Data("somebody else's film".utf8).write(to: u) }
        go(to: .share, tab: "Export")
        let drafts = posting.posts.count
        var acts: [String] = []
        for act in FileGrip.Act.allCases {
            try list()
            await form.loadRecent()
            guard await until(5, { grip() != nil }), let g = grip() else { acts.append("no row for \(act.rawValue)"); continue }
            FinishedFile.board.clearContents()
            try swap()
            await g.run(act).value
            if !did.isEmpty || FinishedFile.board.pasteboardItems?.isEmpty == false { acts.append(act.rawValue) }
            did = []
        }
        try list()
        await form.loadRecent()
        _ = await until(5) { grip() != nil }
        if let g = grip() {
            let mid = NSPoint(x: g.bounds.midX, y: g.bounds.midY)
            g.testBoard = FinishedFile.board
            FinishedFile.board.clearContents()
            try swap()
            hand(.leftMouseDown, mid, in: g)
            hand(.leftMouseDragged, NSPoint(x: mid.x + 30, y: mid.y), in: g)
            hand(.leftMouseUp, NSPoint(x: mid.x + 30, y: mid.y), in: g)
            try? await Task.sleep(for: .milliseconds(300))
            if FinishedFile.board.pasteboardItems?.isEmpty == false { acts.append("drag") }
            hand(.leftMouseDown, mid, in: g, clicks: 2)
            hand(.leftMouseUp, mid, in: g, clicks: 2)
            try? await Task.sleep(for: .milliseconds(300))
            if !did.isEmpty { acts.append("double-click") }
            g.testBoard = nil
        }
        let shown = form.recent.first { $0.path == u.path }?.file ?? ShownFile(path: u.path, mark: "")
        form.post(shown)
        try? await Task.sleep(for: .milliseconds(300))
        if (try? await form.verify(shown)) != nil { acts.append("verify") }
        if form.current?.path == u.path, await form.available(shown) { acts.append("phone") }
        check("B3 a file that was swapped gives no action before the list is read again", acts.isEmpty && posting.posts.count == drafts, "\(acts) \(posting.posts.count - drafts)")
        let says = await until(5) { self.says("The file is gone. It was moved, replaced or deleted.") && grip() == nil }
        check("B3 then its row says so and has nothing to take it by", says && form.current?.path != u.path, "\(grip() == nil)")

        // In a draft.
        try list()
        await form.loadRecent()
        posting.new([u.path], mark: "1-1")
        _ = await until(5) { posting.problem != nil }
        check("B3 a film that is swapped on its way into a draft is not taken", posting.files.isEmpty && posting.problem != nil, "\(posting.files.count)")
        posting.discard()
        posting.new([u.path])
        posting.draft?.title = "Swapped"
        go(to: .share, tab: "Post")
        _ = await until(5) { self.films().contains { $0.window === window && $0.path.hasPrefix(u.path) } && posting.draft?.parts.first?.fingerprint != nil }
        posting.flush()
        let was = posting.draft?.parts.first?.fingerprint, id = posting.draft?.id ?? ""
        try? fm.removeItem(at: u)
        try fm.copyItem(at: film, to: u)
        let player = films().first { $0.window === window }, mark = "Play \(u.lastPathComponent)", offered = self.says(mark)
        player?.toggle()
        try? await Task.sleep(for: .milliseconds(500))
        let still = player?.player?.timeControlStatus != .playing
        let line = "This file was moved, replaced or deleted since it was opened here."
        let told = await until(5) { self.says(line) && !self.says(mark) }
        check("B3 the draft's player does not play the old film for a new file, and the draft says so", player != nil && offered && still && told, "\(offered) \(still) \(told)")
        await press("Check again") { !self.says(line) }
        let now = try? Editor.mark(u)
        check("B3 the person takes the file as it is, and looks at it anew", await until(5) { posting.draft?.parts.first?.fingerprint == now } && now != was && (try? posting.poster.book.post(id)).map(posting.onlooker.has) == false, "\(now ?? "none")")
        posting.discard()
    }

    /// B8: the other Mac's program does not listen and keeps its output open for `holds` seconds.
    private func deaf(_ check: (String, Bool, String) -> Void, _ record: ExportRecord, into id: String, _ original: String, _ folder: URL, patience: Double = 1, holds: Int = 12, started: () -> Int) async throws {
        let form = sharePlace.form, peer = folder.appendingPathComponent("deaf"), limit = ExportModel.patience, n = started(), name = "A Mac that is deaf"
        try Data("#!/bin/sh\ntrap '' TERM\nexec /bin/sleep \(holds)\n".utf8).write(to: peer)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: peer.path)
        var r = record
        r.on = name
        let was = ProcessInfo.processInfo.environment["BOMBILLA_SSH"]
        setenv("BOMBILLA_SSH", peer.path, 1)
        ExportModel.patience = patience
        try runtime.editor.settings.update { $0.macs[name] = .init(ssh: "deaf") }
        Disks.leaving(original)
        defer {
            Disks.stayed(original)
            ExportModel.patience = limit
            if let was { setenv("BOMBILLA_SSH", was, 1) } else { unsetenv("BOMBILLA_SSH") }
            _ = try? runtime.editor.settings.update { $0.macs[name] = nil }
        }
        let begun = Date()
        form.again(r, into: id, over: record.path)
        let asked = form.checking
        _ = await until(Double(holds) + 10) { !form.checking }
        let took = Date().timeIntervalSince(begun), why = form.refused[r.id] ?? ""
        // Nothing of it comes later either.
        try? await Task.sleep(for: .seconds(max(1, Double(holds) + 1 - took)))
        check("B8 another Mac that never ends leaves the form free five seconds after the limit, and nothing starts later", asked && took < patience + 5 && why.contains(name) && started() == n && !form.isBusy && (NSApp.delegate as? AppDelegate)?.posting.wait == nil, "free after \(took) s, \(why) \(started() - n) started")
    }

    /// Whoever starts last plays alone.
    func playing(_ check: (String, Bool, String) -> Void) async throws {
        guard let window, let app = NSApp.delegate as? AppDelegate, let posting = app.posting, let file = sharePlace.form.recent.first(where: { !$0.gone })?.path else { return }
        posting.new([file])
        posting.draft?.title = "Playing"
        go(to: .share, tab: "Post")
        // SwiftUI can put another view there at any time.
        func inPage() -> FilmPlayer? { films().first { $0.window === window && $0.path.hasPrefix(file) } }
        guard await until(5, { inPage()?.player?.currentItem != nil && posting.draft?.parts.first?.fingerprint != nil }) else { return check("S2 the draft has a player", false, "") }
        try? await Task.sleep(for: .milliseconds(600))
        let over = FilmPlayer(frame: NSRect(x: 0, y: 0, width: 90, height: 160)), player = runtime.player
        over.show(file, mark: (try? Editor.mark(URL(fileURLWithPath: file))) ?? "")
        func runs(_ f: FilmPlayer?) -> Bool { f.map { $0.player?.timeControlStatus != .paused } ?? false }
        func start(_ who: String) async {
            switch who {
            case "draft": if !runs(inPage()) { inPage()?.toggle() }
            case "popover": if !runs(over) { over.toggle() }
            case "timeline by hand": await runTool("player.toggle", .object([:]))
            default: _ = try? await call("player.play", [:])
            }
        }
        var wrong: [String] = []
        for pair in [("draft", "timeline by a tool"), ("timeline by hand", "draft"), ("draft", "popover"), ("popover", "timeline by hand"), ("timeline by a tool", "popover"), ("popover", "draft")] {
            _ = try? await call("player.pause", [:])
            inPage()?.player?.pause()
            over.player?.pause()
            _ = await until(2) { !player.isPlaying && !runs(inPage()) && !runs(over) }
            _ = try? await call("player.seek", ["time": .number(0)])
            await start(pair.0)
            try? await Task.sleep(for: .milliseconds(250))
            await start(pair.1)
            try? await Task.sleep(for: .milliseconds(350))
            let now = [("draft", runs(inPage())), ("popover", runs(over)), ("timeline", player.isPlaying)].filter(\.1).map(\.0)
            if now != [String(pair.1.prefix { $0 != " " })] { wrong.append("\(pair.0), then \(pair.1): \(now)") }
        }
        _ = try? await call("player.pause", [:])
        over.close()
        posting.discard()
        check("S2 whoever starts last plays alone: timeline, draft and popover, by hand and by a tool", wrong.isEmpty, "\(wrong)")
    }

    /// A take in Footage and a finished film: the same, each way a take and a film can start.
    private func playingTakes(_ check: (String, Bool, String) -> Void) async {
        let card = footagePlace.card, viewer = card.viewer
        guard let file = sharePlace.form.recent.first(where: { !$0.gone })?.path, let mark = try? Editor.mark(URL(fileURLWithPath: file)),
              let take = project?.media.first(where: { $0.info.video != nil && !$0.isImage && $0.info.duration.seconds >= 10 })?.id else { return check("S2 a take and a film to play", false, "") }
        func fresh(play: Bool) -> FilmPlayer {
            let f = FilmPlayer(frame: NSRect(x: 0, y: 0, width: 90, height: 160))
            f.show(file, mark: mark, play: play)
            return f
        }
        func runs(_ f: FilmPlayer) -> Bool { f.player.map { $0.timeControlStatus != .paused } ?? false }
        func watch() async -> Bool {
            _ = try? await call("ui.footage", ["media": .array([.string(take.raw)]), "play": .bool(true)])
            return await until(5) { viewer.isPlaying }
        }
        // The draft's film is started in its player, a popover's plays as it opens.
        for (name, opens) in [("draft", false), ("popover", true)] {
            let plays = await watch(), film = fresh(play: opens)
            if !opens { film.toggle() }
            let alone = await until(3) { runs(film) && !viewer.isPlaying }
            check("S2 a take in Footage stops when the \(name)'s film starts", plays && alone, "\(plays) \(runs(film)) \(viewer.isPlaying)")
            film.close()
        }
        let film = fresh(play: true)
        _ = await until(3) { runs(film) }
        try? await Task.sleep(for: .milliseconds(300))
        let before = runs(film), byTool = await watch()
        check("S2 a finished film stops when an agent plays a take", await until(2) { !runs(film) } && before && byTool, "\(before) \(byTool)")
        viewer.pause()
        film.toggle()
        _ = await until(3) { runs(film) }
        try? await Task.sleep(for: .milliseconds(300))
        let again = runs(film)
        comeForward()
        window?.makeFirstResponder(viewer)
        press(49, " ", [])
        check("S2 a finished film stops when the person plays a take", await until(2) { viewer.isPlaying && !runs(film) } && again, "\(again) \(viewer.isPlaying) \(runs(film))")
        film.close()
        viewer.close()
        go(to: .share)
    }

    /// The last question keeps its size, and its buttons their place, when a film turns old under it.
    func steady(_ check: (String, Bool, String) -> Void, draft: (String, Bool) throws -> String, track: Track) async throws {
        guard let window, let app = NSApp.delegate as? AppDelegate, let posting = app.posting else { return }
        let long = "A film with a title that goes on for longer than one line of the last question can hold"
        func cut() async { await perform([SetTrack(id: track.id, muted: !(project?.tracks.first { $0.id == track.id }?.muted ?? false))], in: openSession) }
        let one = try draft(long, false), two = [try draft(long + " 1", true), try draft(long + " 2", true)]
        for width in [1440, 1000] {
            resize(width: CGFloat(width), height: 900)
            for queue in [false, true] {
                go(to: .share, tab: queue ? "Queue" : "Post")
                if queue { posting.openQueue(); _ = await until(8) { two.allSatisfy { id in posting.sendable.contains { $0.id == id } } }; posting.askToSendQueue() }
                else { posting.open(one); _ = await until(8) { posting.ready }; posting.askToSend() }
                _ = await until(8) { window.attachedSheet != nil }
                guard let sheet = window.attachedSheet else { check("U2 the question comes up", false, "\(width) \(queue) \(posting.hurdle ?? "") \(posting.sendable.count)"); continue }
                let send = queue ? "Post all \(posting.confirming?.posts.count ?? 0)" : "Post"
                _ = await until(5) { self.says(send, in: sheet) }
                try? await Task.sleep(for: .milliseconds(400))
                func stands() -> [NSRect] { [sheet.frame, place(send, in: sheet) ?? .zero] }
                let before = stands()
                await cut()
                let told = await until(5) { posting.cuts.changed.count >= (queue ? 2 : 1) }
                try? await Task.sleep(for: .milliseconds(500))
                let during = stands(), offers = says("Update video", in: sheet)
                _ = try await call("history.undo", [:])
                _ = await until(5) { posting.cuts.changed.isEmpty }
                try? await Task.sleep(for: .milliseconds(500))
                let after = stands()
                check("U2 the \(queue ? "queue's" : "post's") question and its send button stay in place as a warning comes and goes, \(width) wide", told && offers && before == during && during == after && before[1] != .zero, "\(told) \(offers) \(before) \(during) \(after)")
                posting.confirming = nil
                _ = await until(3) { window.attachedSheet == nil }
            }
        }
        resize(width: 1440, height: 900)
    }
}
#endif
