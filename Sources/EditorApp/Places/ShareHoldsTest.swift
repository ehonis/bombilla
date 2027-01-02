import AppKit
import EditorCore
import EditorKit
import Posting

#if DEBUG
/// The self-test's part on what holds in Share whatever happens around it: others write the same
/// draft, a disk is silent, a question is open, a sign-in comes late.
extension MainWindowController {
    private var drafts: PostModel? { (NSApp.delegate as? AppDelegate)?.posting }

    /// A file of its own, as a job would have placed it.
    private func another(_ film: URL, _ name: String, in folder: URL) throws -> ShownFile {
        let u = folder.appendingPathComponent("\(name) \(UUID().uuidString.prefix(6)).mp4")
        try FileManager.default.copyItem(at: film, to: u)
        return ShownFile(path: u.path, mark: try Editor.mark(u))
    }

    private func draft(_ name: String, with film: ShownFile, queue: Int? = nil) throws -> Post {
        guard let app = NSApp.delegate as? AppDelegate else { throw EditorError(.invalid, "no app") }
        func part(_ f: Platform) -> Part {
            var p = Part(platform: f, account: app.accounts.list.first { $0.platform == f }?.id, file: film.path)
            p.fingerprint = film.mark
            return p
        }
        var p = Post(title: name, parts: [part(.youtube), part(.instagram)])
        p.queue = queue
        try app.posting.poster.book.save(draft: p)
        return p
    }

    /// B5: others write the draft that the person is writing in.
    func others(_ check: (String, Bool, String) -> Void, _ film: URL, _ folder: URL) async throws {
        guard let posting = drafts else { return }
        let book = posting.poster.book, fm = FileManager.default
        func now(_ p: Post) -> Post? { try? book.post(p.id) }
        /// A draft that is open, typed in and changed by somebody else, in the same moment. Then a film comes for it, or not.
        func meet(_ name: String, queue: Int? = nil, film comes: Bool, type: (inout Post) -> Void = { $0.caption = "typed" }, _ they: (Post) throws -> Void) async throws -> (was: Post, new: ShownFile) {
            let old = try another(film, name, in: folder), new = try another(film, name + " new", in: folder), p = try draft(name, with: old, queue: queue)
            go(to: .share, tab: queue == nil ? "Post" : "Queue")
            posting.open(p.id)
            _ = await until(5) { !posting.files.isEmpty && posting.draft == now(p) }
            var wait: PostModel.Wait?
            if comes, posting.waitToReplace(old.path, in: p.id) { wait = posting.exportStarts() }
            if var d = posting.draft { type(&d); posting.draft = d }
            try they(p)
            if let wait { _ = await posting.exported(new, for: wait); posting.ended(wait) }
            posting.flush()
            return (p, new)
        }
        for comes in [false, true] {
            let how = comes ? "while its film is made" : "by itself"
            func has(_ p: Post?, _ new: ShownFile) -> Bool { !comes || p?.parts.first?.file == new.path }
            var (p, new) = try await meet("Title", film: comes) { try book.edit(draft: $0.id) { $0.title = "theirs" } }
            var s = now(p)
            check("B5b a title that an agent changed stays, with what is typed, \(how)", s?.title == "theirs" && s?.caption == "typed" && posting.draft == s && has(s, new) && posting.notice != nil, "\(s?.title ?? "none") \(s?.caption ?? "none") \(posting.notice ?? "no word")")
            (p, new) = try await meet("Part", film: comes) { try book.edit(draft: $0.id) { $0.parts.removeLast() } }
            s = now(p)
            check("B5b a destination that was removed stays out, \(how)", s?.parts.count == 1 && s?.caption == "typed" && posting.draft == s && has(s, new), "\(s?.parts.count ?? -1) \(s?.caption ?? "none")")
            (p, new) = try await meet("Queue", queue: 1, film: comes) { try book.edit(draft: $0.id) { $0.queue = nil } }
            s = now(p)
            check("B5b a draft that was taken out of the queue stays out, \(how)", s?.isQueued == false && s?.caption == "typed" && posting.draft == s && has(s, new), "\(s?.queue ?? -1) \(s?.caption ?? "none")")
            (p, new) = try await meet("Both", film: comes) { try book.edit(draft: $0.id) { $0.caption = "theirs" } }
            s = now(p)
            check("B5b what both wrote is the person's, and the page says so, \(how)", s?.caption == "typed" && posting.draft == s && posting.notice?.contains("Yours was kept") == true && has(s, new), "\(s?.caption ?? "none") \(posting.notice ?? "no word")")
            (p, new) = try await meet("Gone", film: comes) { try book.discard($0.id) }
            try? await Task.sleep(for: .milliseconds(900))
            let back = now(p) != nil, text = posting.draft?.caption, tab = posting.leave(), offers = await until(5) { self.says("Keep as a new draft") }
            check("B5b a discarded draft stays discarded, and what is typed stays on its page, \(how)", !back && text == "typed" && !tab && offers && posting.hurdle != nil && !posting.ready, "back \(back) \(text ?? "no text") leaves \(tab) offers \(offers) \(posting.hurdle ?? "ready")")
            await press("Keep as a new draft") { posting.draft?.id != p.id }
            _ = await until(5) { posting.leave() && posting.draft.flatMap(now) != nil }
            let kept = posting.draft.flatMap(now)
            check("B5b its text goes on as a new draft, \(how)", kept?.caption == "typed" && kept?.id != p.id && kept?.parts.count == 2 && now(p) == nil, "\(kept?.caption ?? "none") \(kept?.id == p.id)")
            posting.discard()
        }

        // The book cannot be written for a while.
        let old = try another(film, "Locked", in: folder), new = try another(film, "Locked new", in: folder), p = try draft("Locked", with: old)
        let posts = runtime.editor.settings.directory.appendingPathComponent("posts").path
        go(to: .share, tab: "Post")
        posting.open(p.id)
        _ = await until(5) { !posting.files.isEmpty && posting.draft == now(p) }
        if posting.waitToReplace(old.path, in: p.id) {
            let wait = posting.exportStarts()
            posting.draft?.caption = "typed"
            try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: posts)
            let took = await posting.exported(new, for: wait)
            posting.ended(wait)
            let right = posting.draft?.caption == "typed" && posting.draft?.parts.first?.file == old.path, told = posting.draftProblem?.remedy.contains(new.name) == true
            posting.open(p.id)
            try? await Task.sleep(for: .milliseconds(1000))
            let still = posting.draft?.caption == "typed" && posting.draftProblem != nil
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: posts)
            let later = await until(6) { now(p)?.caption == "typed" }
            check("B5a what is typed stays while the drafts cannot be written, and is stored once they can", !took && right && told && still && later && posting.draft?.caption == "typed", "took \(took) right \(right) told \(told) still \(still) later \(later) \(posting.draftProblem?.remedy ?? "no word")")
        } else { check("B5a a film is on its way", false, "") }
        posting.discard()

        // Away from the page, only what is stored changes.
        let first = try another(film, "Away", in: folder), second = try another(film, "Away new", in: folder), q = try draft("Away", with: first, queue: 1)
        go(to: .share, tab: "Queue")
        posting.open(q.id)
        _ = await until(5) { !posting.files.isEmpty && posting.draft == now(q) }
        if posting.waitToReplace(first.path, in: q.id) {
            let wait = posting.exportStarts()
            go(to: .edit)
            try book.edit(draft: q.id) { $0.caption = "theirs" }
            let took = await posting.exported(second, for: wait)
            posting.ended(wait)
            try? await Task.sleep(for: .milliseconds(1200))
            let s = now(q)
            check("B5c a queued post that is out of sight gets its film and keeps the old mark, whatever else changed in it", took && s?.caption == "theirs" && s?.parts.allSatisfy { $0.file == second.path && $0.fingerprint == first.mark } == true && posting.draft == s, "\(took) \(s?.caption ?? "none") \(s?.parts.map { $0.fingerprint == first.mark } ?? [])")
            go(to: .share, tab: "Queue")
            posting.open(q.id)
            let looked = await until(5) { now(q)?.parts.allSatisfy { $0.fingerprint == second.mark } == true }
            check("B5c looked at, it has the new one", looked, "")
        } else { check("B5c a film is on its way", false, "") }
        posting.discard()

        // What was seen of the old film says nothing of the new one.
        let seen = try another(film, "Seen", in: folder), d = try draft("Seen", with: seen)
        try book.edit(draft: d.id) { $0.parts.removeLast() }
        go(to: .share, tab: "Post")
        posting.open(d.id)
        posting.onlooker.pretendedInput = .distantPast
        try? await Task.sleep(for: .milliseconds(1500))
        posting.onlooker.pretendedInput = Date()
        let known = await until(5) { now(d).map(posting.onlooker.has) == true }
        let waits = posting.waitToReplace(seen.path, in: d.id), forgot = now(d).map(posting.onlooker.has) == false
        check("13 a look at a post is over the moment its film is made again", known && waits && forgot, "\(known) \(waits) \(forgot)")
        posting.stopWaiting()
        posting.discard()
    }

    /// B5d: an agent prepares a draft again, or takes a destination out of it, while the person writes in it.
    func replaced(_ check: (String, Bool, String) -> Void, _ film: URL, _ folder: URL) async throws {
        guard let posting = drafts else { return }
        let book = posting.poster.book, short = try another(film, "Short", in: folder), long = try another(film, "Long", in: folder)
        func now(_ p: Post) -> Post? { try? book.post(p.id) }
        func bytes(_ p: Post) -> Data? { try? Data(contentsOf: runtime.editor.settings.directory.appendingPathComponent("posts/\(p.id).json")) }
        /// Open, with two films for one channel. The second has words of its own.
        func opened(_ name: String, queue: Int? = nil) async throws -> Post {
            var p = try draft(name, with: short, queue: queue)
            p.parts[1] = Part(platform: .youtube, account: p.parts[0].account, file: long.path, caption: "of the long one")
            p.parts[1].fingerprint = long.mark
            try book.save(draft: p)
            go(to: .share, tab: queue == nil ? "Post" : "Queue")
            posting.open(p.id)
            _ = await until(5) { posting.files.count == 2 && posting.draft == now(p) }
            return p
        }
        /// As `post.prepare` does it: with parts of its own.
        func again(_ p: Post, _ parts: [Int], file: ShownFile? = nil) throws {
            try book.edit(draft: p.id) { d in
                for i in parts { d.parts[i] = Part(platform: d.parts[i].platform, account: d.parts[i].account, file: file?.path ?? d.parts[i].file) }
                (d.title, d.by) = ("theirs", "Claude")
            }
        }
        func letGo() { if posting.isGone { posting.discard() }; posting.discard() }

        var p = try await opened("Both again")
        posting.draft?.parts[1].caption = "typed"
        try again(p, [0, 1])
        var theirs = now(p)
        posting.flush()
        posting.onlooker.pretendedInput = Date()
        let offers = await until(5) { self.says("Claude prepared this draft again, or removed a destination you were writing in. What you wrote is still here.") && self.says("Keep as a new draft") }
        try? await Task.sleep(for: .milliseconds(1500))
        posting.queueDraft(true)
        posting.askToSend()
        _ = await until(5) { !posting.asking }
        let stays = posting.draft?.parts[1].caption == "typed" && posting.draft?.title == "Both again"
        let held = !posting.leave() && !posting.ready && posting.confirming == nil && theirs.map(posting.onlooker.has) == false
        check("B5d words of one of two films for a channel stay on the page when both are prepared again, and go on no other film", offers && stays && held && now(p) == theirs, "offers \(offers) stays \(stays) held \(held) \(now(p)?.parts.map { $0.caption ?? "none" } ?? [])")
        await press("Keep as a new draft") { posting.draft?.id != p.id }
        _ = await until(5) { posting.leave() && posting.draft.flatMap(now) != nil }
        let kept = posting.draft.flatMap(now)
        check("B5d they go on as a new draft, each with its own film", kept?.parts.map(\.file) == [short.path, long.path] && kept?.parts[1].caption == "typed" && now(p) == theirs, "\(kept?.parts.map { $0.caption ?? "none" } ?? [])")
        posting.discard()
        try? book.discard(p.id)

        p = try await opened("First again")
        posting.draft?.parts[1].caption = "typed"
        try again(p, [0])
        posting.flush()
        var s = now(p)
        check("B5d words stay with their film when only the other one is prepared again", !posting.isGone && s?.title == "theirs" && s?.parts.map(\.caption) == [nil, "typed"] && s?.parts[1].file == long.path && posting.draft == s, "gone \(posting.isGone) \(s?.parts.map { $0.caption ?? "none" } ?? [])")
        letGo()

        p = try await opened("Taken out")
        posting.draft?.parts[1].caption = "typed"
        try book.edit(draft: p.id) { $0.parts.remove(at: 1) }
        theirs = now(p)
        posting.flush()
        check("B5d words in a destination that was removed stay on the page", posting.isGone && !posting.leave() && posting.draft?.parts.last?.caption == "typed" && now(p) == theirs, "gone \(posting.isGone) \(posting.draft?.parts.count ?? -1)")
        letGo()
        try? book.discard(p.id)

        // Opening puts in the marks, and the video of an empty destination. Nobody wrote anything.
        p = try draft("Untouched", with: short)
        (p.parts[0].fingerprint, p.parts[1].file, p.parts[1].fingerprint) = (nil, "", nil)
        try book.save(draft: p)
        go(to: .share, tab: "Post")
        posting.open(p.id)
        let filled = await until(5) { posting.draft?.parts.last?.file == short.path }, unsaved = posting.draft != now(p)
        try again(p, [0, 1], file: long)
        let shows = await until(6) { posting.draft == now(p) && posting.files.map(\.path) == [long.path] && posting.draft?.parts.allSatisfy { $0.fingerprint == long.mark } == true }
        check("B5d a draft that was only opened shows what an agent prepared again, and asks nothing", filled && unsaved && shows && !posting.isGone && posting.leave() && posting.draft?.title == "theirs" && posting.notice != nil, "filled \(filled) unsaved \(unsaved) shows \(shows) gone \(posting.isGone) \(posting.files.map(\.name))")
        letGo()

        // The draft an agent prepared again is not the page's to throw away. It keeps its place and gets its film.
        for open in [true, false] {
            let new = try another(film, "Short new", in: folder)
            p = try await opened("Waits", queue: 7)
            guard posting.waitToReplace(short.path, in: p.id) else { check("B5d a film is on its way", false, ""); continue }
            let wait = posting.exportStarts()
            posting.draft?.parts[1].caption = "typed"
            try again(p, [0, 1])
            if !open {
                posting.flush()
                let was = bytes(p), gone = posting.isGone
                posting.discard()
                check("B5d Discard lets go of the page, and not of the draft an agent prepared again", gone && was != nil && bytes(p) == was && posting.draft == nil && posting.wait == wait && now(p)?.queue == 7, "gone \(gone) same \(bytes(p) == was) waits \(posting.wait == wait)")
            }
            let took = await posting.exported(new, for: wait)
            posting.ended(wait)
            s = now(p)
            let page = open ? posting.isGone && posting.draft?.parts[1].caption == "typed" && posting.draft?.parts[0].file == short.path : posting.draft == nil
            check("B5d its film reaches it \(open ? "while the page holds what was written" : "after the page was let go")", took && page && s?.parts.map(\.file) == [new.path, long.path] && s?.parts[1].caption == nil && s?.queue == 7, "\(took) \(page) \(s?.parts.map { ($0.file as NSString).lastPathComponent } ?? [])")
            letGo()
            try? book.discard(p.id)
        }
    }

    /// B5f, B5g, S12 and S13: an agent prepares a draft again right after the person took a destination out, or added one with
    /// words of its own. Until they choose Keep or Discard nobody sends it, and nobody is told that it is on the screen.
    func undecided(_ check: (String, Bool, String) -> Void, _ film: URL, _ folder: URL) async throws {
        guard let app = NSApp.delegate as? AppDelegate, let posting = drafts, let platforms = AppDelegate.pretended else { return }
        let book = posting.poster.book, file = try another(film, "Undecided", in: folder)
        func now(_ p: Post) -> Post? { try? book.post(p.id) }
        /// What an agent is told when it is refused, or nil.
        func refusal(_ name: String, _ args: [String: JSONValue]) async -> String? {
            guard let tool = uiTools.first(where: { $0.name == name }) else { return "no tool" }
            do {
                _ = try await EditContext.$current.withValue(EditContext(author: Author(kind: .agent, name: "self-test", id: "self-test"))) { try await tool.call(runtime.editor, arguments: .object(args)) }
                return nil
            } catch { return (error as? EditorError)?.message ?? "\(error)" }
        }
        func decides(_ s: String?) -> Bool { s?.contains("Keep as a new draft") == true && s?.contains("Discard") == true }
        func rules(_ r: AgentRule) async throws { for a in app.accounts.list { try await app.accounts.accounts.setAgentRule(a.id, r) }; app.accounts.reload() }
        try await rules(AgentRule(posts: .whenAsked, upTo: .public, perDay: 50))
        for what in ["B5d words of a destination that was prepared again", "B5f a destination that was taken out", "B5g words of a destination that was added"] {
            let adds = what.hasPrefix("B5g"), writes = what.hasPrefix("B5d")
            var p = try draft("Undecided", with: file)
            let second = p.parts[1]
            if adds { p.parts.removeLast(); try book.save(draft: p) }
            go(to: .share, tab: "Post")
            posting.open(p.id)
            _ = await until(5) { !posting.files.isEmpty && posting.draft == now(p) }
            if adds, let more = posting.more.first(where: { $0.platform == .instagram }) {
                posting.add(more)
                posting.draft?.parts[1].caption = "typed"
            } else if writes { posting.draft?.parts[1].caption = "typed" } else { posting.draft?.parts.removeLast() }
            let mine = posting.draft
            try book.edit(draft: p.id) { d in
                d.parts = [p.parts[0], second].map { var n = Part(platform: $0.platform, account: $0.account, file: $0.file); n.fingerprint = $0.fingerprint; return n }
                (d.title, d.by) = ("theirs", "Claude")
            }
            let theirs = now(p), calls = await platforms.calls.count
            func asks() async {
                go(to: .edit)
                let said = await refusal("ui.post", ["id": .string(p.id)])
                check("S13 ui.post does not say that a draft is shown while its page is kept aside (\(what.prefix(3)))", decides(said) && posting.inView == nil && posting.draft == mine && here == .share, "\(said ?? "shown") \(posting.inView ?? "none")")
            }
            // The tool that sends finds out by itself that the page has to be kept aside, and here it is already.
            if writes { await asks() }
            let told = await refusal("post.send", ["ids": .array([.string(p.id)]), "asked": .string("post it"), "withoutLook": .bool(true)])
            try? await Task.sleep(for: .milliseconds(300))
            let quiet = await platforms.calls.count == calls
            check("\(what): the page is kept aside when an agent prepared the draft again, and the stored one is as the agent left it", posting.isGone && posting.draft == mine && now(p) == theirs && !posting.ready, "gone \(posting.isGone) \(posting.draft?.parts.map { $0.caption ?? "none" } ?? []) \(now(p)?.parts.count ?? -1)")
            check("\(what): no agent sends that draft before the person chose, also where it may send unseen", decides(told) && quiet && now(p)?.isDraft == true, "\(told ?? "it went") quiet \(quiet)")
            if now(p)?.isDraft == false { continue }
            if !writes { await asks() }
            var kept: String?
            if adds {
                posting.keep()
                _ = await until(5) { posting.draft.flatMap(now) != nil && posting.leave() }
                check("B5g kept, the words are in a draft of their own", posting.draft?.id != p.id && posting.draft.flatMap(now)?.parts.last?.caption == "typed" && now(p) == theirs, "\(posting.draft?.parts.map { $0.caption ?? "none" } ?? [])")
                kept = posting.draft?.id
            } else { posting.discard() }
            let shown = await refusal("ui.post", ["id": .string(p.id)])
            check("S13 after \(adds ? "Keep" : "Discard") the same call shows the draft the agent prepared (\(what.prefix(3)))", shown == nil && posting.inView == p.id && posting.draft?.title == "theirs" && posting.draft?.parts.count == 2, "\(shown ?? "shown") \(posting.inView ?? "none")")
            posting.discard()
            if let kept { try? book.discard(kept) }
        }
        try await rules(AgentRule(posts: .afterLook, upTo: .public, perDay: 50))

        // The large picture is of a film that goes somewhere.
        let option = try another(film, "Option", in: folder), new = try another(film, "Prepared", in: folder), p = try draft("Large", with: file)
        go(to: .share, tab: "Post")
        posting.open(p.id)
        _ = await until(5) { !posting.files.isEmpty && posting.draft == now(p) }
        for part in posting.draft?.parts ?? [] { posting.pick(file.path, for: part.id) }
        await posting.add([option.path])
        posting.flush()
        let before = posting.preview?.path
        posting.draft?.caption = "typed"
        try book.edit(draft: p.id) { d in
            d.parts = d.parts.map { var n = Part(platform: $0.platform, account: $0.account, file: new.path); n.fingerprint = new.mark; return n }
        }
        posting.flush()
        let unread = posting.files.map(\.path) == [option.path] && posting.preview == nil
        let read = await until(6) { posting.files.count == 2 }
        check("S12 the large picture is of a film that goes somewhere, and not of one that is only there to choose", before == file.path && unread && read && posting.preview?.path == new.path && Set(posting.files.map(\.path)) == [option.path, new.path], "unread \(unread) \(posting.preview?.name ?? "none") of \(posting.files.map(\.name))")
        for i in posting.draft?.parts.indices ?? 0..<0 { posting.draft?.parts[i].file = "" }
        check("S12 with no film in any destination it is the first of them", posting.preview != nil && posting.preview == posting.files.first, posting.preview?.name ?? "none")
        posting.discard()
        try? book.discard(p.id)
    }

    /// How long the window stood still at most while `work` was done.
    private func stillness(_ work: () async -> Void) async -> Double {
        var last = Date(), most = 0.0
        let beat = Task { while !Task.isCancelled { most = max(most, Date().timeIntervalSince(last)); last = Date(); try? await Task.sleep(for: .milliseconds(20)) } }
        await work()
        most = max(most, Date().timeIntervalSince(last))
        beat.cancel()
        return most
    }

    /// B8: a disk that doesn't answer holds up nobody, and nothing is done without its answer.
    func silent(_ check: (String, Bool, String) -> Void, _ film: URL, _ folder: URL) async throws {
        guard let posting = drafts, let home = project else { return }
        let form = sharePlace.form, disk = folder.appendingPathComponent("Silent"), stands = FinishedFile.instead
        try FileManager.default.createDirectory(at: disk, withIntermediateDirectories: true)
        let file = try another(film, "Far", in: disk)
        var did: [String] = []
        FinishedFile.instead = { what, _ in did.append(what) }
        defer { SlowDisk.set(nil); FinishedFile.instead = stands }
        go(to: .share, tab: "Export")
        // The disk of the system is the one of the test's files too: it answers the others only after this.
        func quiet(_ seconds: Double) { SlowDisk.set(disk.path, until: Date().addingTimeInterval(seconds)) }
        func awake() async { SlowDisk.set(nil); try? await Task.sleep(for: .milliseconds(200)); _ = await until(6) { await file.isThere() == true } }
        func runs(_ f: FilmPlayer) -> Bool { f.player.map { $0.timeControlStatus != .paused } ?? false }
        func told() -> Bool { message?.0.contains("doesn’t answer") == true }

        show("")
        let player = FilmPlayer(frame: NSRect(x: 0, y: 0, width: 90, height: 160))
        quiet(3)
        var stood = await stillness {
            player.show(file.path, mark: file.mark, play: true)
            _ = await until(4) { told() }
        }
        let silentThen = !runs(player) && told()
        await awake()
        player.toggle()
        let plays = await until(5) { runs(player) }
        check("B8 a film on a silent disk does not hold up the window, says so, and plays once the disk is back", stood < 0.5 && silentThen && plays, "stood \(stood) s, \(silentThen) \(message?.0 ?? "no word") \(plays)")
        // Started in AVKit's own way, it waits for the answer as well.
        player.toggle()
        _ = await until(2) { !runs(player) }
        show("")
        quiet(3)
        stood = await stillness {
            player.player?.play()
            _ = await until(4) { told() }
        }
        check("B8 the same for the player's own button", stood < 0.5 && told() && !runs(player), "stood \(stood) s \(message?.0 ?? "no word") \(runs(player))")
        player.close()
        await awake()

        show("")
        let grip = FileGrip(frame: .zero)
        (grip.file, grip.isThere) = (file, { await form.available($0) })
        quiet(3)
        stood = await stillness { await grip.run(.reveal).value }
        check("B8 nothing is done with a file whose disk is silent", stood < 0.5 && told() && did.isEmpty, "stood \(stood) s \(message?.0 ?? "no word") \(did)")
        await awake()

        let u = URL(fileURLWithPath: file.path), digest = try home.renderDigest()
        let r = ExportRecord(project: home, package: openSession?.url, path: file.path, preset: form.recent.first?.record.preset ?? "reel", format: nil, digest: digest, fingerprint: try Editor.fingerprint(u), mark: file.mark)
        let p = try draft("Far", with: file)
        _ = await until(5) { form.canExportAgain }
        quiet(4)
        var took = 0.0
        stood = await stillness {
            let begun = Date()
            form.again(r, into: p.id, over: file.path)
            _ = await until(6) { !form.checking }
            took = Date().timeIntervalSince(begun)
        }
        check("B8 a film is not made again while its disk is silent, and the button is free after two seconds", stood < 0.5 && took < 3 && form.refused[r.id]?.contains("doesn’t answer") == true && !form.isBusy && posting.wait == nil, "stood \(stood) s, took \(took) s, \(form.refused[r.id] ?? "no word")")
        await awake()
        _ = await until(6) { await PatientReads.shared.ask("for \(r.id)") { true } == true }
        try? posting.poster.book.discard(p.id)

        // An older look that comes back last does not take the newer one's place.
        let near = try another(film, "Near", in: folder), watch = CutWatch(ExportBook(directory: runtime.editor.settings.directory))
        quiet(1)
        let late = Task { await watch.look(at: [file.path]) }
        try? await Task.sleep(for: .milliseconds(150))
        await watch.look(at: [near.path])
        let newer = watch.marks[near.path] == near.mark
        await late.value
        check("13 the answer that comes last is not the newest one's", newer && watch.marks[near.path] == near.mark && watch.marks[file.path] == nil, "\(newer) \(watch.marks.count)")
        await awake()

        // The notice knows the file by the job, not by what lies there when it is made.
        let job = await runtime.jobs.start("export", about: .object(["path": .string(near.path), "projectId": .string("project_other"), "project": .string("Other film")])) { _ in
            .object(["path": .string(near.path), "mark": .string(near.mark)])
        }
        _ = try? await runtime.jobs.wait(job, timeout: 5)
        try FileManager.default.removeItem(atPath: near.path)
        try FileManager.default.copyItem(atPath: film.path, toPath: near.path)
        let mark = (try? await runtime.jobs.info(job)).map(ExportNews.about)?["mark"]
        check("B7b the notice of an export is about the file the job placed", mark == near.mark, mark ?? "none")
    }

    /// S5 and U1: what a click on a notice does while a question is open, and how the last question names its films.
    func sheets(_ check: (String, Bool, String) -> Void, _ film: URL) async {
        guard let window, let posting = drafts, let id = project?.id.raw else { return }
        func open() -> NSAlert {
            let a = NSAlert()
            a.messageText = "An open question"
            a.addButton(withTitle: "Close")
            a.beginSheetModal(for: window) { _ in }
            return a
        }
        func buttons() -> [NSButton] { window.attachedSheet?.contentView?.allSubviews.compactMap { $0 as? NSButton } ?? [] }
        for other in [false, true] {
            go(to: .edit)
            let question = open()
            _ = await until(2) { window.attachedSheet != nil }
            showExported(["path": film.path, "projectId": other ? "project_other" : id, "project": "Other film", "mark": (try? Editor.mark(film)) ?? ""])
            // Longer than any sheet needs to go.
            try? await Task.sleep(for: .milliseconds(2600))
            let waited = here == .edit && window.attachedSheet === question.window
            window.endSheet(question.window)
            let there = await until(4) { other ? buttons().contains { $0.title == "Show in Finder" } : self.here == .share && self.sharePlace.tab == "Export" }
            check("S5 a click on a notice counts once the open question is answered\(other ? ", for another project too" : "")", waited && there, "\(waited) \(there) \(here)")
            buttons().first { $0.title == "Close" }?.performClick(nil)
            _ = await until(3) { window.attachedSheet == nil }
        }
        showExported(["path": film.path, "projectId": "project_other", "project": "Other film", "mark": ""])
        _ = await until(3) { window.attachedSheet != nil }
        let names = buttons().map(\.title)
        let text = window.attachedSheet.map { self.says("It is from “Other film”, which is not open now. It is in \(film.deletingLastPathComponent().lastPathComponent), but it couldn’t be checked.", in: $0) } == true
        check("S5 a file that nobody knows is not offered, and its folder is named", names == ["Close"] && text, "\(names) \(text)")
        buttons().first { $0.title == "Close" }?.performClick(nil)
        _ = await until(3) { window.attachedSheet == nil }
        // What is written on a page that can't be stored keeps the page there. The click still says where the film is.
        for known in [true, false] {
            guard let file = try? ShownFile(path: film.path, mark: Editor.mark(film)), let p = try? draft("Notice", with: file) else { break }
            go(to: .share, tab: "Post")
            posting.open(p.id)
            _ = await until(5) { !posting.files.isEmpty }
            posting.draft?.caption = "typed"
            try? posting.poster.book.discard(p.id)
            posting.flush()
            show("")
            let went = go(to: .share, tab: "Export"), lies = "It is in \(film.deletingLastPathComponent().lastPathComponent), but it couldn’t be checked"
            showExported(["path": film.path, "projectId": id, "project": "This film", "mark": known ? file.mark : ""])
            _ = await until(3) { self.message?.0.contains(film.lastPathComponent) == true }
            let says = message?.0 ?? ""
            check("S5 a click on a notice says where the film is when the page can't be left\(known ? "" : ", also of a film that couldn't be checked")", !went && sharePlace.tab == "Post" && posting.draft?.caption == "typed" && (known ? says.contains("Share › Export") : says.contains(lies) && !says.contains("›")), "went \(went) \(sharePlace.tab) \(says)")
            posting.discard()
            guard !known else { continue }
            show("")
            showExported(["path": film.path, "projectId": id, "project": "This film", "mark": ""])
            let there = await until(3) { self.sharePlace.tab == "Export" }
            check("S5 a film that couldn't be checked is not in the list, and the notice says so there too", there && message?.0.contains(lies) == true, "\(there) \(message?.0 ?? "no word")")
        }
        posting.stopWaiting()
    }

    /// S7 and U1.
    func connecting(_ check: (String, Bool, String) -> Void, _ film: URL, _ folder: URL) async throws {
        guard let window, let app = NSApp.delegate as? AppDelegate, let posting = drafts, let home = project else { return }
        let book = posting.poster.book, accounts = app.accounts!, exports = ExportBook(directory: runtime.editor.settings.directory)
        let file = try another(film, "Connect", in: folder)
        var one = try draft("First", with: file), two = try draft("Second", with: file)
        for p in [one, two] { try book.edit(draft: p.id) { for i in $0.parts.indices { $0.parts[i].account = nil } } }
        (one, two) = (try book.post(one.id), try book.post(two.id))
        // Two platforms on one visit, and both for the draft.
        go(to: .share, tab: "Post")
        _ = await until(5) { posting.posts.contains { $0.id == one.id } }
        posting.open(one.id)
        sharePlace.tab = "Accounts"
        for f in [Platform.youtube, .instagram] {
            accounts.connect(f)
            _ = await until(8) { accounts.signingIn == nil }
        }
        await press("Back to draft") { self.sharePlace.tab == "Post" }
        posting.flush()
        let got = try book.post(one.id).parts.map(\.account)
        check("S7 each account that was connected on a visit goes to the draft", got.allSatisfy { $0 != nil }, "\(got) \(sharePlace.tab) for \(accounts.visitor ?? "none")")
        // Answered only after the page was left and opened again for another draft.
        sharePlace.tab = "Accounts"
        accounts.connect(.youtube)
        sharePlace.tab = "Post"
        posting.open(two.id)
        sharePlace.tab = "Accounts"
        let quick = accounts.signingIn == nil
        _ = await until(8) { accounts.signingIn == nil }
        try? await Task.sleep(for: .milliseconds(300))
        let offered = says("Back to draft"), same = try book.post(two.id) == two
        check("S7 a sign-in of an earlier visit is for no later draft", !quick && !offered && same, "quick \(quick) offered \(offered) same \(same)")

        // One of two films of a post was cut since.
        let wide = try another(film, "Wide", in: folder)
        for (f, digest) in [(file, try home.renderDigest()), (wide, "of another cut")] {
            try exports.add(ExportRecord(project: home, package: openSession?.url, path: f.path, preset: "reel", format: nil, digest: digest, fingerprint: Editor.fingerprint(of: f.mark), mark: f.mark))
        }
        try book.edit(draft: two.id) { ($0.parts[1].file, $0.parts[1].fingerprint) = (wide.path, wide.mark) }
        two = try book.post(two.id)
        go(to: .share, tab: "Post")
        posting.open(two.id)
        _ = await until(5) { posting.files.count == 2 }
        var rows: [LastSight.Row] = []
        for p in two.parts { rows.append(.init(post: two, part: p, account: "Somebody", file: try await VideoFile.read(p.file), picture: nil)) }
        posting.confirming = LastSight(posts: [two], rows: rows)
        _ = await until(5) { window.attachedSheet != nil }
        let sheet = window.attachedSheet, line = "“\(wide.name)”: the film changed after this export."
        let named = await until(6) { sheet.map { self.says(line, in: $0) } == true }
        check("U1 of two films in one post the one that changed is named", named, "\(posting.cuts.changed.count)")
        posting.confirming = nil
        _ = await until(3) { window.attachedSheet == nil }
        posting.discard()
        for p in [one, two] { try? book.discard(p.id) }
    }
}
#endif
