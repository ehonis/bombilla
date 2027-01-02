import AVFoundation
import EditorCore
import EditorKit
import Posting
import SwiftUI
import UniformTypeIdentifiers

/// What the last sheet shows. Nothing that changes under it changes the sheet.
struct LastSight: Identifiable {
    struct Row { var post: Post, part: Part, account: String, file: VideoFile, picture: NSImage? }
    let posts: [Post], rows: [Row]
    var id: String { "sheet " + posts.map(\.id).joined() }
}

/// What the posts in Share show and do.
@MainActor @Observable
final class PostModel {
    @ObservationIgnored let poster: Poster
    let accounts: AccountsModel
    /// What there is between the person and the posts now.
    @ObservationIgnored var sight: () -> Sight = { Sight() }
    /// The window of the question about `confirming`, while it is up.
    @ObservationIgnored weak var question: NSWindow?
    @ObservationIgnored let onlooker: Onlooker
    /// Whether an agent could post the open draft now, where agents may.
    var forAgents: String? { message?.post == draft ? message?.text : nil }
    // The file check may still be waiting when another draft comes into view.
    private var message: (post: Post, text: String)?
    /// Shows Share › Export.
    @ObservationIgnored var goToExport: () -> Void = {}
    /// Which files show a cut that was changed since.
    let cuts: CutWatch
    /// The draft that gets the film that is exported next, or the one that is being made. One at a time.
    struct Wait: Equatable {
        let id = UUID()
        let draft: String
        /// The file whose place the film takes in it, when it is the same film made again.
        var old: String?
        /// Its export runs. Only what becomes of that ends it then, whatever is opened meanwhile.
        var runs = false
    }
    private(set) var wait: Wait?
    func waits(_ id: String?) -> Bool { wait != nil && wait?.draft == id }
    /// Posts of the queue that got a new film, which the person has not seen yet.
    private var renewed: [String: String] = [:]
    private var exportFailures: [String: ShareProblem] = [:]
    var draftProblem: ShareProblem? { problem ?? draft.flatMap { exportFailures[$0.id] } }

    private(set) var posts: [Post] = []
    /// The draft being written, which may not be on disk yet; nil while a sent post is shown.
    var draft: Post? {
        didSet {
            if draft?.id != oldValue?.id { openingAccounts = accounts.list }
            if draft != oldValue { save() }
        }
    }
    private(set) var shown: String?
    /// The page with the queue is open.
    private(set) var showsQueue = false
    /// The parts of the place the posts are in.
    enum Page: String { case post = "Post", queue = "Queue", sent = "Sent" }
    /// What is shown with nothing open.
    private var resting = Page.post
    var page: Page { showsQueue ? .queue : draft != nil ? .post : sent != nil ? .sent : resting }
    /// The files of the queue as they are now; nil: it cannot be read.
    private(set) var known: [String: VideoFile?] = [:]
    /// Videos to choose from in this draft, in the order they were added.
    private(set) var files: [VideoFile] = [] { didSet { if files != oldValue { startReading() } } }
    private(set) var pictures: [String: NSImage] = [:]
    #if DEBUG
    var delayPicture = false
    func testNotice(_ text: String?) { notice = text }
    #endif
    var preview: VideoFile? {
        #if DEBUG
        if delayPicture { return nil }
        #endif
        // Of a destination, when one has any: a film that is only there to choose from goes nowhere.
        let used = draft?.parts.map(\.file).filter { !$0.isEmpty } ?? []
        return used.isEmpty ? files.first : files.first { used.contains($0.path) }
    }
    /// An agent changed the draft that is open.
    private(set) var notice: String?
    /// Parts whose video the person chose by hand.
    @ObservationIgnored private var picked: Set<String> = []
    private(set) var asking = false
    private(set) var problem: ShareProblem?
    var trouble: String? { problem?.remedy }
    /// Exactly what the person is asked to confirm, and what then goes out.
    var confirming: LastSight? { didSet { openingAccounts = accounts.list; changedByTool() } }
    /// Beginnings and ends of pages that are in sight, and those that were since the page came up.
    @ObservationIgnored var inSight: Set<Edge> = []
    @ObservationIgnored private var read: Set<Edge> = []
    @ObservationIgnored private var lastInSight: Set<Edge> = []
    /// The page is another one, or longer, before the edges in sight say so.
    private func startReading() { (read, lastInSight) = ([], []) }
    /// When a tool last changed what is shown, or its size changed. A look starts over then.
    @ObservationIgnored private(set) var changed = Date.distantPast
    @ObservationIgnored private var size: (page: String, words: CGSize, viewport: CGSize, height: CGFloat, accounts: [Account])?
    // Accounts can change before the first measurement of a new page.
    @ObservationIgnored private var openingAccounts: [Account]?
    @ObservationIgnored let pages = NSHashTable<ReadingPage>.weakObjects()
    func words(on page: String) -> ReadingPage? {
        pages.allObjects.first { $0.page == page && $0.window != nil }
    }
    func changedByTool() { startReading(); changed = Date() }
    struct Edge: Hashable { var page: String, end: Bool }

    /// The open draft as it was last seen on disk; nil while it was never written.
    private var saved: Post?
    /// A new draft as it came up. It is no file before something is written in it.
    private var blank: Post?
    private var isStored: Bool { draft != nil && draft == (saved ?? blank) }
    private var saving: Task<Void, Never>?
    /// The open draft that somebody discarded, or prepared again (`by`) without a part that is written in.
    private var gone: (id: String, by: String?)?
    /// What is written in it stays on the page, and is stored only as another draft.
    var isGone: Bool { aside != nil }
    /// The draft whose page is kept aside until the person chooses Keep or Discard.
    var aside: String? { draft?.id == gone?.id ? draft?.id : nil }
    nonisolated static func undecided(_ id: String) -> EditorError {
        EditorError(.conflict, "the person has changes in \(id) that are not decided: it was changed or discarded while they were in it. Ask them to choose “Keep as a new draft” or Discard under Share, then look at it with post_get")
    }
    var goneText: String {
        (gone?.by.map { "\($0) prepared this draft again, or removed a destination you were writing in." } ?? "This draft was discarded meanwhile.").capitalizedFirst + " What you wrote is still here."
    }
    /// Whether posts are what the person has before them. With their page away only what is stored changes.
    @ObservationIgnored var isUp: () -> Bool = { true }
    /// The open draft's videos are read once its page is there.
    @ObservationIgnored private var unread = false
    @ObservationIgnored private var reading: UUID?
    private var stamp: Date?
    private var book: PostBook { poster.book }

    init(_ poster: Poster, accounts: AccountsModel, exports: ExportBook) {
        (self.poster, self.accounts, onlooker, cuts) = (poster, accounts, Onlooker(accounts.accounts), CutWatch(exports))
        reload()
    }

    var sent: Post? { draft == nil ? posts.first { $0.id == shown } : nil }

    /// Looks for changes while the window is open: an agent's, or how far a post got.
    func watch() async {
        while !Task.isCancelled {
            if book.stamp != stamp { reload(); accounts.reload() }
            if unread, reading == nil, isUp() { readVideos(looked: false) }
            if showsQueue { await readQueue() }
            await look()
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
    }

    /// Apart from the look at the post, which never waits for a disk or a list of exports.
    func watchCuts() async {
        while !Task.isCancelled {
            await lookAtCuts()
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
    }

    private func lookAtCuts() async {
        var held = Set(files.map(\.path))
        for part in draft?.parts ?? [] { held.insert(part.file) }
        for row in confirming?.rows ?? [] { held.insert(row.file.path) }
        if showsQueue {
            for post in queue { for part in post.parts { held.insert(part.file) } }
        }
        await cuts.look(at: held)
    }

    /// Keep even a zero measurement so a collapse and return starts the look over.
    func laidOut(page: String, words: CGSize, viewport: CGSize, height: CGFloat, accounts: [Account]) -> Bool {
        if let size, size.page == page,
           size.words != words || size.viewport != viewport || size.height != height || size.accounts != accounts {
            changedByTool()
        } else if let openingAccounts, openingAccounts != accounts {
            changedByTool()
        }
        openingAccounts = nil
        size = (page, words, viewport, height, accounts)
        return viewport.width > 0 && viewport.height > 0 && height > 0
    }

    /// What is in full before the person: the sheet, or the open draft as it is on disk.
    private func look() async {
        let there = confirming?.posts ?? draft.flatMap { $0 == saved && !isGone ? [$0] : nil } ?? []
        let any = CGEventType(rawValue: ~0)!, sight = self.sight(), page = confirming?.id ?? draft?.id ?? ""
        // Sample the marked content and its clip together with the outer window.
        // A delayed layout callback could let one look count with the old sizes.
        let front: Bool
        if sight.isClear, let words = words(on: page), let scroll = words.enclosingScrollView {
            front = laidOut(page: page, words: sight.words.size, viewport: scroll.contentSize, height: words.bounds.height, accounts: accounts.list)
        } else { front = false }
        // A film that came while the post was out of sight is seen from now on.
        if front, confirming == nil, draft?.parts.contains(where: { p in file(p).map { $0.fingerprint != p.fingerprint } ?? false }) == true {
            assignFiles(choose: false)
            changedByTool()
        }
        // Twice in a row: the first time can still be the page as it was before a change.
        if front { read.formUnion(inSight.intersection(lastInSight)) }
        lastInSight = inSight
        let whole = read.isSuperset(of: [Edge(page: page, end: false), Edge(page: page, end: true)])
        // One whose film is being made again is looked at when it is there.
        let here = there.filter { accounts.letsAgents($0) && !isBeingMade($0.id) }
        onlooker.look(at: here, inFront: front, inFull: whole, changed: changed, input: Date().addingTimeInterval(-CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: any)))
        var say: String?
        if let d = draft, accounts.letsAgents(d), !d.parts.contains(where: posts.sent) {
            if d == saved, onlooker.has(d) {
                say = try? await MediaReads.files.run {
                    for part in d.parts where !part.file.isEmpty {
                        guard let mark = try? VideoFile.mark(URL(fileURLWithPath: part.file)) else {
                            return "Video unavailable. Reconnect its drive and reopen the draft."
                        }
                        if mark != part.fingerprint { return "Reopen this draft to review the current video." }
                    }
                    return "Reviewed. An agent may post this when you ask."
                }
                guard d == draft, !Task.isCancelled else { return }
            } else if !accounts.letsUnseen(d) {
                if sight.hindrance == .offScreen { say = "Move the whole window onto the screen to let your agent post this on request." }
                else if !whole { say = "Read to the end to let your agent post this on request." }
            }
        }
        if let d = draft, let say {
            if say != forAgents { message = (d, say) }
        } else if message != nil { message = nil }
    }

    /// The posts went out of sight. What the person looks at next starts from the beginning.
    func left() {
        startReading()
        size = nil
        openingAccounts = accounts.list
        onlooker.look(at: [], inFront: false, inFull: false, changed: changed, input: .distantPast)
    }

    private func reload() {
        stamp = book.stamp
        posts = book.all()
        if let wait, !posts.contains(where: { $0.id == wait.draft && $0.isDraft && !$0.isQueued }) { stopWaiting() }
        guard let id = draft?.id else { return }
        guard let there = posts.first(where: { $0.id == id }) else {
            if saved != nil, isMissing(id) { gone = (id, nil) }
            return
        }
        if !there.isDraft { if saving == nil, !isGone { (draft, notice, problem) = (nil, nil, nil) } }
        // What is being written waits for its turn to be stored, which puts the two together.
        else if isStored, there != saved { notice = Self.changed(there, .nothing); show(there, looked: false) }
    }

    /// Whether it is not there, rather than not to be read.
    private func isMissing(_ id: String) -> Bool {
        do { _ = try book.post(id); return false } catch { return (error as? EditorError)?.code == .notFound }
    }

    private static func changed(_ p: Post, _ met: Post.Met) -> String {
        ((p.by ?? "an agent") + " changed this draft" + (met == .nothing ? ". Look at it again." : " while you were in it. Yours was kept.")).capitalizedFirst
    }

    // MARK: choosing

    /// `mark`: the video as it was shown where it was chosen. Another one in its place is not taken.
    func new(_ paths: [String] = [], mark: String? = nil) {
        guard leave() else { return }
        var p = Post()
        p.parts = parts()
        (saved, blank, files, notice, problem, showsQueue) = (nil, p, [], nil, nil, false)
        (draft, shown, unread) = (p, p.id, false)
        if !paths.isEmpty { Task { if draft?.id == p.id { await add(paths, mark: mark) } } }
    }

    /// Whether the open draft is on disk, so that something else can take its place.
    /// When it cannot be written, `problem` says why, beside it.
    func leave() -> Bool { flush(); return draft == nil || isStored }

    /// One for each account that works. With none yet, one for each platform: the draft keeps its
    /// video, and the account is chosen once there is one.
    private func parts() -> [Part] {
        let all = Platform.allCases.filter(\.canPost)
        let ready = all.compactMap { f in accounts.list.first { $0.platform == f && $0.state == .connected }.map { Part(platform: f, account: $0.id, file: "") } }
        return ready.isEmpty ? all.map { Part(platform: $0, file: "") } : ready
    }

    /// The person connected this account for the draft and comes back to it. What goes elsewhere stays as it is.
    func take(_ a: Account) {
        guard var d = draft else { return }
        for i in d.parts.indices where d.parts[i].platform == a.platform && account(d.parts[i]) == nil { d.parts[i].account = a.id }
        if d != draft { draft = d; changedByTool() }
    }

    func open(_ id: String) {
        guard leave() else { return }
        // What saving had to say is about this draft, so it stays only with it.
        if draft?.id != id { (notice, problem) = (nil, nil) }
        guard let p = try? book.post(id) else { return }
        showsQueue = false
        show(p)
    }

    /// The post that is really shown, for an agent that asked for one. A page that is aside is none.
    var inView: String? { showsQueue || isGone ? nil : draft?.id ?? sent?.id }

    /// `looked`: the person opened it, and sees its videos as they are now.
    private func show(_ p: Post, looked: Bool = true) {
        shown = p.id
        changedByTool()
        guard p.isDraft else { draft = nil; return }
        (saved, draft, files, gone) = (p, p, [], nil)
        readVideos(looked: looked)
    }

    /// Reads the open draft's videos, now or when its page is there. In the queue a post keeps the
    /// mark of a video until the person looks at it, whoever changed the post.
    private func readVideos(looked: Bool) {
        unread = true
        guard isUp(), let d = draft else { return }
        let turn = UUID()
        reading = turn
        Task {
            if draft?.id == d.id { await add(d.parts.map(\.file).filter { !$0.isEmpty }, choose: false, looked: looked || !d.isQueued) }
            if reading == turn { (reading, unread) = (nil, !isUp()) }
        }
    }

    /// What is written in a draft that is gone, as a draft of its own.
    func keep() { if isGone, let draft { again(draft) } }

    /// A new draft with everything of another post.
    func again(_ p: Post) {
        flush()
        var d = Post(title: p.title, caption: p.caption)
        d.parts = p.parts.map {
            var n = Part(platform: $0.platform, account: $0.account, file: $0.file, caption: $0.caption, privacy: $0.privacy)
            (n.title, n.publishAt) = ($0.title, $0.publishAt)
            return n
        }
        (saved, blank, unread) = (nil, nil, false)
        (draft, shown, files) = (d, d.id, [])
        (notice, problem) = (nil, nil)
        Task { if draft?.id == d.id { await add(d.parts.map(\.file), choose: false) } }
    }

    func discard() {
        saving?.cancel()
        saving = nil
        if let d = draft { showsQueue = d.isQueued }
        // Prepared again it is not what is written here: that stays, and only the page goes.
        if let d = draft, !isGone || gone?.by == nil {
            if waits(d.id) { stopWaiting() }
            exportFailures[d.id] = nil
            try? book.discard(d.id)
            accounts.accounts.forgetSeen(d.id)
        }
        (draft, saved, shown, files, notice, problem) = (nil, nil, nil, [], nil, nil)
        reload()
    }

    // MARK: the draft

    private func save(after seconds: Double = 0.4) {
        guard draft != nil, !isStored, !isGone else { return }
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { flush() }
        }
    }

    func flush() {
        saving?.cancel()
        saving = nil
        guard let d = draft, !isStored, !isGone else { return }
        do { try write(d.id) } catch {
            switch (error as? EditorError)?.code {
            case .notFound: (gone, problem) = ((d.id, nil), nil)
            // It was sent, and the page closes.
            case .conflict: break
            default:
                problem = ShareProblem("Can’t save this draft. Check the settings folder and available space.", error)
                save(after: 2)
            }
        }
        reload()
    }

    /// The one way a draft is changed from here. What the person wrote in it since it was last seen
    /// goes onto the draft as it is stored now, then `more`. Only what was really written is taken
    /// for stored; when it could not be, all stays as it was and `write` says why.
    private func write(_ id: String, _ more: (inout Post) -> Void = { _ in }) throws {
        let mine = draft?.id == id && !isGone ? draft : nil, known = saved
        var was: Post?, met: Post.Met? = .nothing, now: Post
        if let mine, known == nil {
            now = mine
            more(&now)
            try book.save(draft: now)
        } else {
            now = try book.edit(draft: id) { d in
                was = d
                if let mine, let known { met = d.take(mine, since: known, chosen: picked) }
                if met == nil { gone = (id, d.by ?? "an agent") }
                more(&d)
            }
        }
        guard mine != nil else { return }
        saving?.cancel()
        saving = nil
        if isGone { (notice, problem) = (nil, nil); return changedByTool() }
        if let was, let known, let met, was != known {
            notice = Self.changed(was, met)
            files.removeAll { f in known.parts.contains { $0.file == f.path } && !now.parts.contains { $0.file == f.path } }
            unread = true
            changedByTool()
        }
        (saved, draft, problem) = (now, now, nil)
    }

    /// Reads videos and gives each platform the one of its shape.
    /// `looked`: each part gets the mark of its video as it is now.
    func add(_ paths: [String], choose: Bool = true, mark: String? = nil, looked: Bool = true) async {
        guard let id = draft?.id else { return }
        let previous = files
        if choose { exportFailures[id] = nil }
        for path in paths {
            do {
                let f = try await VideoFile.read(path)
                if let mark, !Editor.fits(f.fingerprint, mark) { throw EditorError(.conflict, "\(f.name) is another file by now") }
                await loadPicture(f)
                guard draft?.id == id else { return }
                include(f)
            } catch {
                guard draft?.id == id else { return }
                let remedy = choose ? "Choose another file or reconnect its drive." : "Reconnect its drive and reopen the draft."
                problem = ShareProblem("Can’t read the video. \(remedy)", error)
            }
        }
        if draft?.id == id {
            let before = draft
            if choose || (looked && isUp()) { assignFiles(choose: choose) }
            if before != draft || previous != files { changedByTool() }
        }
    }

    private func loadPicture(_ f: VideoFile) async {
        if pictures[f.fingerprint + f.path] == nil { pictures[f.fingerprint + f.path] = await Self.picture(f) }
    }

    private func include(_ f: VideoFile) {
        if let i = files.firstIndex(where: { $0.path == f.path }) { files[i] = f } else { files.append(f) }
    }

    private func assignFiles(choose: Bool) {
        guard var d = draft else { return }
        assign(&d, files, choose: choose)
        draft = d
    }

    private func assign(_ d: inout Post, _ files: [VideoFile], choose: Bool) {
        for i in d.parts.indices {
            // Two cards of one channel each keep the video their title and caption are about.
            let alone = !d.parts.contains { $0.id != d.parts[i].id && $0.platform == d.parts[i].platform && $0.account == d.parts[i].account }
            if (choose && alone && !picked.contains(d.parts[i].id)) || d.parts[i].file.isEmpty { d.parts[i].file = d.parts[i].platform.pick(files, for: d.parts[i], of: d)?.path ?? "" }
            // The person is looking at the file as it is now.
            d.parts[i].fingerprint = files.first { $0.path == d.parts[i].file }?.fingerprint
        }
        if d.title.isEmpty, let f = files.first { d.title = f.title }
    }

    /// Whether another file than the one shown here is at its place, or none.
    func isOther(_ f: VideoFile) -> Bool { cuts.marks[f.path].map { $0 != f.fingerprint } ?? false }
    /// The person takes the file as it is now, and looks at it anew.
    func lookAgain(_ f: VideoFile) { problem = nil; Task { await add([f.path], choose: false) } }

    func pick(_ path: String, for part: String) {
        guard var d = draft, let i = d.parts.firstIndex(where: { $0.id == part }) else { return }
        picked.insert(part)
        (d.parts[i].file, d.parts[i].fingerprint) = (path, files.first { $0.path == path }?.fingerprint)
        draft = d
    }

    func remove(_ f: VideoFile) {
        files.removeAll { $0.path == f.path }
        guard var d = draft else { return }
        for i in d.parts.indices where d.parts[i].file == f.path {
            let other = d.parts[i].platform.pick(files, for: d.parts[i], of: d)
            (d.parts[i].file, d.parts[i].fingerprint) = (other?.path ?? "", other?.fingerprint)
        }
        draft = d
    }

    private static let kinds: [UTType] = [.mpeg4Movie, .quickTimeMovie, .movie]

    func choose(newDraft: Bool = false) {
        let panel = NSOpenPanel()
        (panel.allowsMultipleSelection, panel.allowedContentTypes) = (true, Self.kinds)
        panel.message = "Choose the finished video. Add a vertical and a horizontal version to give each platform its own"
        let original = draft?.id
        Task {
            guard await Sheets.run(panel, on: (NSApp.delegate as? AppDelegate)?.window.window) == .OK,
                  draft?.id == original else { return }
            let paths = panel.urls.map(\.path)
            if newDraft { new(paths) } else if original != nil { await add(paths) }
        }
    }

    /// To Share › Export, where the film is made. The draft gets the file when it is done.
    func exportFirst() {
        // An untouched new draft has no file yet. Save it before linking it
        // so the finished export can still find it after a tab change.
        guard let draft, !draft.isQueued, !isGone else { return }
        blank = nil
        guard leave() else { return }
        waitForExport()
        goToExport()
    }

    func waitForExport() {
        guard let draft, !draft.isQueued, !isGone, wait?.runs != true else { return }
        wait = Wait(draft: draft.id)
        exportFailures[draft.id] = nil
    }

    /// The same film is made again: where the post has the old file it gets the new one.
    func waitToReplace(_ old: String, in id: String) -> Bool {
        flush()
        guard wait?.runs != true, let p = try? book.post(id), p.isDraft, p.parts.contains(where: { $0.file == old }) else { return false }
        exportFailures[id] = nil
        wait = Wait(draft: id, old: old)
        onlooker.forget(id)
        changedByTool()
        return true
    }

    /// Nobody makes a film for it. Once one is being made, only `ended` or `exported` ends the wait.
    func stopWaiting() { if wait?.runs != true { wait = nil } }
    func exportStarts() -> Wait? { wait?.runs = true; return wait }
    func ended(_ w: Wait?, _ why: String? = nil) {
        guard let w, wait?.id == w.id else { return }
        wait = nil
        if let why { exportFailures[w.draft] = .export(why) }
    }

    /// Its film is made again: it waits, and nothing seen counts.
    private func isBeingMade(_ id: String) -> Bool { wait?.old != nil && waits(id) }
    private func isRenewed(_ p: Post) -> Bool { p.parts.contains { $0.file == renewed[p.id] && known[$0.file]??.fingerprint != $0.fingerprint } }
    /// What keeps it from going is no fault: a film that is on its way, or came and was not seen yet.
    func isCalm(_ p: Post) -> Bool { isBeingMade(p.id) || isRenewed(p) }

    /// The film is made. True when the draft that waited for it has it now, and no other file at its place.
    func exported(_ film: ShownFile, for w: Wait?) async -> Bool {
        guard let w, wait?.id == w.id else { return false }
        defer { if wait?.id == w.id { wait = nil } }
        do {
            let file = try await VideoFile.read(film.path)
            guard Editor.fits(file.fingerprint, film.mark) else { return false }
            await loadPicture(file)
            return deliver(file, w)
        } catch {
            exportFailures[w.draft] = ShareProblem("Can’t read the exported film. Find the file or export it again.", error)
            return false
        }
    }

    /// Puts the film into the draft as it is stored now, whatever became of it while the film was made.
    private func deliver(_ file: VideoFile, _ w: Wait) -> Bool {
        // Of a page whose videos are not read yet it is not known which one suits where.
        let open = draft?.id == w.draft, all = open && !unread ? files.filter { $0.path != file.path } + [file] : nil
        var has = false, queued = false
        do {
            try write(w.draft) { d in
                queued = d.isQueued
                if let old = w.old {
                    for i in d.parts.indices where d.parts[i].file == old {
                        d.parts[i].file = file.path
                        // In the queue it keeps the mark of the old file until the person looks at the new one.
                        if !queued { d.parts[i].fingerprint = file.fingerprint }
                    }
                } else if queued { return }
                else if let all, !isGone, d.parts.allSatisfy({ p in p.file.isEmpty || all.contains { $0.path == p.file } }) { assign(&d, all, choose: true) }
                else { for i in d.parts.indices where d.parts[i].file.isEmpty { (d.parts[i].file, d.parts[i].fingerprint) = (file.path, file.fingerprint) } }
                has = d.parts.contains { $0.file == file.path }
            }
        } catch {
            has = false
            // Discarded or sent meanwhile, it just has no use for the film.
            if ![.notFound, .conflict].contains((error as? EditorError)?.code) {
                exportFailures[w.draft] = ShareProblem("Couldn’t add \(file.name), which is in \(((file.path as NSString).deletingLastPathComponent as NSString).lastPathComponent). Choose it there once the draft can be saved.", error)
            }
        }
        if has {
            if queued { renewed[w.draft] = file.path }
            if open, !isGone {
                if let i = files.firstIndex(where: { $0.path == w.old }) { files[i] = file } else { include(file) }
                changedByTool()
            }
        }
        reload()
        return has
    }

    func add(_ m: More) {
        guard let d = draft else { return }
        var part = Part(platform: m.platform, account: m.account?.id, file: "")
        guard m.asks else {
            let f = m.platform.pick(files, for: part, of: d)
            (part.file, part.fingerprint) = (f?.path ?? "", f?.fingerprint)
            draft?.parts.append(part)
            return
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.kinds
        panel.message = "Choose the other video. A vertical one of up to 3 minutes becomes a Short"
        Task {
            guard await Sheets.run(panel, on: (NSApp.delegate as? AppDelegate)?.window.window) == .OK,
                  draft?.id == d.id, let path = panel.url?.path else { return }
            await add([path], choose: false)
            guard draft?.id == d.id, let f = files.first(where: { $0.path == path }) else { return }
            (part.file, part.fingerprint) = (f.path, f.fingerprint)
            picked.insert(part.id)
            draft?.parts.append(part)
            changedByTool()
        }
    }

    /// One more place the draft can go to.
    struct More {
        var platform: Platform, account: Account?, name: String
        /// It needs a video first.
        var asks = false
    }

    /// Accounts the draft does not go to yet; a platform without one is there
    /// once. A YouTube channel takes a Short and a long video in one post.
    var more: [More] {
        Platform.allCases.filter(\.canPost).flatMap { p -> [More] in
            let used = draft?.parts.filter { $0.platform == p } ?? [], there = accounts.list.filter { $0.platform == p }
            if there.isEmpty { return used.isEmpty ? [More(platform: p, account: nil, name: p.name)] : [] }
            return there.compactMap { a in
                let mine = used.filter { $0.account == a.id }, name = there.count > 1 ? " \(a.handle ?? a.name)" : ""
                if mine.isEmpty { return More(platform: p, account: a, name: "\(p.name) \(a.handle ?? a.name)") }
                guard p == .youtube, mine.allSatisfy({ !$0.file.isEmpty }) else { return nil }
                if let f = p.pick(files.filter { f in !mine.contains { $0.file == f.path } }) { return More(platform: p, account: a, name: f.kind(p) + name) }
                return More(platform: p, account: a, name: "Another YouTube video\(name)…", asks: true)
            }
        }
    }

    func file(_ p: Part) -> VideoFile? { files.first { $0.path == p.file } }
    func picture(_ p: Part) -> NSImage? { file(p).flatMap { pictures[$0.fingerprint + $0.path] } }
    func account(_ p: Part) -> Account? { accounts.list.first { $0.id == p.account } }

    func checks(_ p: Part) -> [Check] {
        guard let d = draft else { return [] }
        if p.file.isEmpty { return [Check(stops: true, text: "Choose a video")] }
        return p.platform.checks(p, of: d, file: file(p), account: account(p))
    }

    /// The first thing in the way. Its card can be out of sight, so it is said beside the button too.
    var hurdle: String? {
        guard let d = draft, !d.parts.isEmpty else { return "Choose where it goes" }
        if isGone { return goneText }
        if d.parts.allSatisfy(\.file.isEmpty) { return "Choose a video" }
        if isBeingMade(d.id) { return "Waiting for the export" }
        return d.parts.compactMap { p in self.checks(p).first(where: \.stops).map { p.platform.says($0.text) } }.first
    }
    var ready: Bool { hurdle == nil }

    // MARK: sending

    /// Asks the platforms who the accounts are and reads every file once more, then shows what would go out.
    func askToSend() {
        guard !asking, let id = draft?.id else { return }
        asking = true
        flush()
        Task {
            defer { asking = false }
            await accounts.accounts.check()
            accounts.reload()
            guard draft?.id == id else { return }
            await add(draft?.parts.map(\.file) ?? [], choose: false)
            await lookAtCuts()
            if ready, let d = draft, d.id == id {
                confirming = LastSight(posts: [d], rows: d.parts.compactMap { p in file(p).map { .init(post: d, part: p, account: account(p)?.label ?? "?", file: $0, picture: picture(p)) } })
            }
        }
    }

    // MARK: the queue

    var queue: [Post] { posts.filter(\.isQueued).sorted { ($0.queue ?? 0, $0.created, $0.id) < ($1.queue ?? 0, $1.created, $1.id) } }
    /// Sent today and not all there: on its way, or stopped somewhere.
    var moving: [Post] {
        posts.filter { p in !p.isDraft && p.parts.contains { [.sending, .processing].contains($0.state) || ($0.state.canRetry && ($0.sent ?? .distantPast).timeIntervalSinceNow > -86_400) } }
            .sorted(by: Post.earlier)
    }
    var halted: [(post: Post, part: Part)] { posts.goOn(since: Date().addingTimeInterval(-86_400)) }

    func openQueue() {
        // Only what saving has to say now is about more than the draft that closes.
        notice = nil
        guard leave() else { return }
        (draft, saved, shown, files, problem, showsQueue) = (nil, nil, nil, [], nil, true)
        reload()
        Task { await readQueue() }
    }

    /// Goes to a part, with what was made last open in it.
    func turn(to p: Page) {
        switch p {
        case .queue: openQueue()
        case .post:
            guard draft == nil else { return }
            (showsQueue, shown, resting) = (false, nil, .post)
            if let last = posts.first(where: { $0.isDraft && !$0.isQueued }) { open(last.id) }
        case .sent:
            guard leave() else { return }
            (draft, saved, shown, files, notice, problem, showsQueue, resting) = (nil, nil, posts.first { !$0.isDraft }?.id, [], nil, nil, false, .sent)
            reload()
        }
    }

    /// Into the queue or out of it, for the draft that is open.
    func queueDraft(_ on: Bool) {
        if isGone { return }
        draft?.queue = on ? book.end : nil
        if on {
            if waits(draft?.id) { stopWaiting() }
            openQueue()
        }
    }

    func leaveQueue(_ p: Post) { change(p) { $0.queue = nil } }

    func change(_ p: Post, _ edit: (inout Post) -> Void) {
        guard showsQueue else { return }
        do { try write(p.id, edit); problem = nil } catch { problem = ShareProblem("Can’t change the queue. Reopen the draft and try again.", error) }
        reload()
    }

    /// One place up or down.
    func move(_ p: Post, _ by: Int) {
        var all = queue
        guard let i = all.firstIndex(where: { $0.id == p.id }), all.indices.contains(i + by) else { return }
        all.swapAt(i, i + by)
        // Counted anew, since two can have the same number.
        for (n, q) in all.enumerated() where q.queue != n + 1 { change(q) { $0.queue = n + 1 } }
    }

    func chooseMany() {
        let panel = NSOpenPanel()
        (panel.allowsMultipleSelection, panel.allowedContentTypes) = (true, Self.kinds)
        panel.message = "Choose finished videos. Each becomes a post of its own in the queue"
        let original = draft?.id
        Task {
            guard await Sheets.run(panel, on: (NSApp.delegate as? AppDelegate)?.window.window) == .OK,
                  draft?.id == original else { return }
            await queue(panel.urls.map(\.path))
            changedByTool()
        }
    }

    /// Each video as a post of its own at the end of the queue.
    func queue(_ paths: [String]) async {
        var wrong: [String] = []
        for path in paths {
            do {
                let f = try await VideoFile.read(path)
                // Only tall ones go to the platforms that show nothing else.
                var p = Post(title: f.title, parts: parts().filter { $0.platform == .youtube || f.isTall })
                for i in p.parts.indices { (p.parts[i].file, p.parts[i].fingerprint) = (f.path, f.fingerprint) }
                if p.parts.isEmpty { p.parts = [Part(platform: .youtube, file: f.path)] }
                p.queue = book.end
                try book.save(draft: p)
            } catch { wrong.append(ShareProblem.text(for: error)) }
        }
        if showsQueue { problem = wrong.isEmpty ? nil : ShareProblem("Some videos couldn’t be queued. Check the files and try again.", wrong.joined(separator: "\n")) }
        reload()
    }

    /// Reads what is new or changed: an export under the same name, or a disk that is back.
    private func readQueue() async {
        for path in Set(queue.flatMap(\.parts).map(\.file)) where !path.isEmpty {
            if let there = known[path], there?.fingerprint == (try? VideoFile.mark(URL(fileURLWithPath: path))) { continue }
            let f = try? await VideoFile.read(path)
            known[path] = .some(f)
            if let f { await loadPicture(f) }
        }
    }

    func queued(_ p: Part) -> VideoFile? { known[p.file] ?? nil }
    func queuedPicture(_ p: Part) -> NSImage? { queued(p).flatMap { pictures[$0.fingerprint + $0.path] } }

    /// What keeps a post of the queue from going, or nil.
    func hurdle(_ p: Post, in all: [Post]) -> String? {
        if p.parts.isEmpty { return "Choose where it goes" }
        if isBeingMade(p.id) { return "Waiting for the export" }
        // The first of two stays, so only what is before it counts.
        if let t = p.twice(in: Array(all.prefix { $0.id != p.id })) { return "\(t.platform.name) gets the same video from another post in the queue" }
        let before = all.prefix { $0.id != p.id }.flatMap(\.parts).map(\.id)
        if p.parts.contains(where: { before.contains($0.id) }) { return "It is a copy of another post's file. Make it as a new post" }
        for part in p.parts {
            if part.file.isEmpty { return "\(part.platform.name): Choose a video" }
            if known[part.file] == nil { return "Reading the video…" }
            if isRenewed(p) { return "Click Edit to review the new export" }
            if part.fingerprint == nil, queued(part) != nil { return "\(part.platform.name): The video could not be read before. Open the post and look at it again" }
            if let c = part.platform.checks(part, of: p, file: queued(part), account: account(part)).first(where: \.stops) { return part.platform.says(c.text) }
        }
        return nil
    }

    /// Those that can go, in their order.
    var sendable: [Post] { let q = queue; return q.filter { hurdle($0, in: q) == nil } }

    func askToSendQueue() {
        guard !asking else { return }
        (asking, notice) = (true, nil)
        Task {
            defer { asking = false }
            await accounts.accounts.check()
            accounts.reload()
            reload()
            await readQueue()
            await lookAtCuts()
            let all = sendable
            guard showsQueue, !all.isEmpty else { return }
            confirming = LastSight(posts: all, rows: all.flatMap { d in d.parts.compactMap { p in queued(p).map { .init(post: d, part: p, account: account(p)?.label ?? "?", file: $0, picture: queuedPicture(p)) } } })
        }
    }

    func stopAll() { for p in moving { for part in p.parts where part.state == .sending { stop(part) } } }

    func goOnWithAll() {
        let all = halted
        Task {
            var wrong: [String] = []
            for h in all { do { try await poster.retry(h.post.id, h.part.id) } catch { wrong.append("\(h.post.title) — \(ShareProblem.text(for: error))") } }
            if showsQueue { problem = wrong.isEmpty ? nil : ShareProblem("Some uploads couldn’t resume. Check Sent.", wrong.joined(separator: "\n")) }
            reload()
        }
    }

    /// The click. Sends what stood on the sheet, whatever the draft says by now.
    func send(_ seen: [Post]) {
        confirming = nil
        saving?.cancel()
        saving = nil
        Task {
            do {
                try await poster.send(seen)
                if !showsQueue, let one = seen.first, draft?.id == one.id { (draft, saved, shown, problem) = (nil, nil, one.id, nil) }
            } catch {
                if showsQueue || seen.contains(where: { $0.id == shown }) { problem = ShareProblem("Couldn’t send the post. Check Sent before trying again.", error) }
            }
            reload()
        }
    }

    func retry(_ post: Post, _ part: Part, isNotThere: Bool = false) {
        Task {
            do { try await poster.retry(post.id, part.id, isNotThere: isNotThere) } catch {
                if showsQueue || sent?.id == post.id { problem = ShareProblem("Couldn’t resume. Check the account and video, then try again.", error) }
            }
            reload()
        }
    }

    func check(_ post: Post, _ part: Part) {
        Task {
            do { try await poster.check(post.id, part.id) } catch {
                if showsQueue || sent?.id == post.id { problem = ShareProblem("Couldn’t check the upload. Look on the platform before sending again.", error) }
            }
            reload()
        }
    }

    func stop(_ part: Part) { Task { await poster.stop(part.id) } }
    func refresh() { Task { await poster.refresh() } }

    static func picture(_ f: VideoFile, size: CGFloat = 240) async -> NSImage? { await FilmPicture.make(f.path, mark: f.fingerprint, size: size) }
}

/// Share › Post, Queue and Sent: drafts, what was sent, and the button that sends.
struct PostView: View {
    @Bindable var model: PostModel
    let showAccounts: () -> Void
    let export: ExportModel
    var onPage: (PostModel.Page) -> Void = { _ in }

    var body: some View {
        HStack(spacing: Theme.gap) {
            if model.showsList { PostList(model: model).frame(width: 240) }
            Group {
                if let draft = model.draft { DraftView(id: draft.id, model: model, showAccounts: showAccounts, export: export).id(draft.id) }
                else if model.showsQueue { QueueView(model: model, export: export) }
                else if let p = model.sent { SentView(model: model, post: p).id(p.id) }
                else if model.page == .sent {
                    ShareEmpty(export: export, symbol: "tray", heading: "Nothing posted yet", line: "Posts show here with their links, and how far each upload is.") {
                        Button("Start a draft") { model.new() }.soft(.main)
                    }
                } else {
                    ShareStart(model: model, export: export, showAccounts: showAccounts)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(Theme.ground))
        .font(.system(size: 12))
        .foregroundStyle(Color(Theme.text))
        .task { await model.watch() }
        .task { await model.watchCuts() }
        .onChange(of: model.page) { onPage(model.page) }
        .sheet(item: $model.confirming) { s in
            if s.posts.count == 1, let p = s.posts.first { ConfirmView(model: model, sight: s, post: p, export: export) } else { ConfirmAllView(model: model, sight: s, export: export) }
        }
    }
}

private struct PostList: View {
    var model: PostModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.page == .post { Button { model.new() } label: { Label("New post", systemImage: "plus").frame(maxWidth: .infinity) }.soft() }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if model.page == .post { section("Drafts", model.posts.filter { $0.isDraft && !$0.isQueued }) } else { section(nil, model.posts.filter { !$0.isDraft }) }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(Theme.pane))
    }

    @ViewBuilder private func section(_ name: String?, _ posts: [Post]) -> some View {
        if posts.isEmpty { Text("No drafts yet").quiet(11).padding(8).frame(maxWidth: .infinity, alignment: .leading) } else {
            if let name { Text(name).quiet(11).padding(.horizontal, 8).padding(.top, 8) }
            ForEach(posts) { p in
                Button { model.open(p.id) } label: {
                    HStack(spacing: 10) {
                        FilmThumb(part: p.parts.first { !$0.file.isEmpty })
                        VStack(alignment: .leading, spacing: 3) {
                            Text(p.title.isEmpty ? "No title" : p.title).lineLimit(1)
                            HStack(spacing: 4) {
                                if let s = p.worst { Image(systemName: s.symbol).foregroundStyle(s.color) }
                                Text(p.isDraft && p.by != nil ? "By \(p.by!)" : p.created.inARow).foregroundStyle(Color(p.isDraft && p.by != nil ? Theme.agent : Theme.quiet)).lineLimit(1)
                            }
                            .font(.system(size: 11))
                            Text(p.goesTo).quiet(11).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(Theme.control).opacity(model.shown == p.id ? 1 : 0), in: .rect(cornerRadius: Theme.controlRadius, style: .continuous))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: a draft

private struct DraftView: View {
    let id: String
    @Bindable var model: PostModel
    let showAccounts: () -> Void
    let export: ExportModel
    @State private var discarding = false

    private var draft: Binding<Post> { Binding { model.draft ?? Post() } set: { if model.draft != nil { model.draft = $0 } } }

    var body: some View {
        GeometryReader { g in
            let large = g.size.width >= 900 ? model.preview : nil
            HStack(spacing: Theme.gap) {
                editor(large: large)
                if let f = large {
                    SharePicture(file: f, isOther: model.isOther(f)).id(f.fingerprint + f.path)
                        .frame(width: min(360, g.size.width * 0.32))
                        .clipShape(.rect(cornerRadius: Theme.paneRadius))
                        .padding([.vertical, .trailing], Theme.gap)
                }
            }
        }
        .confirmationDialog(model.isGone ? "Discard what you wrote here?" : "Discard this draft?", isPresented: $discarding) { Button("Discard", role: .destructive) { model.discard() } }
    }

    private func editor(large: VideoFile?) -> some View {
        VStack(spacing: 0) {
            ShareDestinations(model: model, showAccounts: showAccounts)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if model.draft?.isQueued == true { Button { model.openQueue() } label: { Label("Queue", systemImage: "chevron.left") }.soft(.bare) }
                    if let n = model.notice { Text(n).foregroundStyle(Color(Theme.agent)) }
                    if let n = model.draft?.note {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("From \(model.draft?.by ?? "an agent")").font(.system(size: 11)).foregroundStyle(Color(Theme.agent))
                            Text(n).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    videos(large: large)
                    field("Title") { TextField("Video title", text: draft.title, axis: .vertical).softInput() }
                    field("Caption") { CaptionField(text: draft.caption) }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Where it goes").quiet(11)
                        ForEach(draft.parts) { PartCard(model: model, part: $0, showAccounts: showAccounts) }
                        if !model.more.isEmpty {
                            Menu {
                                ForEach(Array(model.more.enumerated()), id: \.offset) { _, m in
                                    Button(m.name) { model.add(m) }
                                }
                            } label: {
                                Label("Add destination", systemImage: "plus")
                            }
                            .menuStyle(.borderlessButton).fixedSize()
                        }
                    }
                }
                .edges(of: id, model)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .frame(maxWidth: 688, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.isGone {
                HStack(spacing: 10) {
                    Text(model.goneText).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Keep as a new draft") { model.keep() }.soft(.main).fixedSize()
                }
                .padding(.horizontal, 24).padding(.vertical, 6)
                .frame(maxWidth: 688, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if let t = model.draftProblem {
                ShareFailure(problem: t)
                    .padding(.horizontal, 24).padding(.vertical, 6)
                    .frame(maxWidth: 688, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 10) {
                Button("Discard") { discarding = true }.soft(.bare)
                Spacer()
                if model.isGone { EmptyView() }
                else if let h = model.hurdle { Text(model.waits(model.draft?.id) && export.progress != nil ? "Waiting for the export" : h).quiet(11).lineLimit(2).multilineTextAlignment(.trailing) }
                else if let s = model.forAgents { Text(s).font(.system(size: 11)).foregroundStyle(Color(Theme.agent)).lineLimit(2).multilineTextAlignment(.trailing) }
                if model.isGone { EmptyView() }
                else if model.draft?.isQueued == true {
                    Button("Unqueue") { model.queueDraft(false) }.soft()
                    Button("Done") { model.openQueue() }.soft(.main)
                } else {
                    Button("Queue") { model.queueDraft(true) }.soft().disabled(!model.ready || model.asking)
                    Button(model.asking ? "Checking…" : "Review and post…") { model.askToSend() }.soft(.main).disabled(!model.ready || model.asking)
                }
            }
            .padding(12)
            .background(Color(Theme.pane))
        }
    }

    private func videos(large: VideoFile?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Video").quiet(11)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(model.files, id: \.path) { f in
                    HStack(spacing: 10) {
                        if f != large {
                            if model.isOther(f) { Thumbnail(image: nil, tall: f.isTall) } else { FilmButton(file: f, image: model.pictures[f.fingerprint + f.path]) }
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(f.name).fixedSize(horizontal: false, vertical: true).help(f.path)
                            Text(f.facts).quiet(11).fixedSize(horizontal: false, vertical: true)
                            if model.isOther(f) {
                                Text("This file was moved, replaced or deleted since it was opened here.").fixedSize(horizontal: false, vertical: true)
                                Button("Check again") { model.lookAgain(f) }.soft()
                            }
                            Button("Remove") { model.remove(f) }.buttonStyle(.plain).quiet(11)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(Theme.pane), in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
                }
            }
            if let id = model.draft?.id, !model.waits(id) {
                ForEach(model.files.filter { model.cuts.changed[$0.path] != nil }, id: \.path) { f in
                    StaleLine(model: model, export: export, post: id, file: f.path, title: model.files.count > 1 ? f.name : nil)
                }
            }
            HStack(spacing: 8) {
                if let p = export.progress, model.waits(model.draft?.id) {
                    Text("Exporting \(Int(p * 100))%").monospacedDigit()
                    Button("Stop") { export.stop() }.soft()
                } else {
                    Button(model.files.isEmpty ? "Choose a video…" : "Add another version…") { model.choose() }.soft(model.files.isEmpty ? .main : .plain)
                    if export.hasProject, !export.hasCut, model.draft?.isQueued == false { Button("Add a clip in Edit") { export.edit() }.soft() }
                    if export.hasCut, model.draft?.isQueued == false { Button(model.files.isEmpty ? "Export this film…" : "Export settings…") { model.exportFirst() }.soft().disabled(export.isBusy) }
                }
            }
        }
    }

    private func field(_ name: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) { Text(name).quiet(11); content() }
    }
}

private struct PartCard: View {
    var model: PostModel
    @Binding var part: Part
    let showAccounts: () -> Void

    private func show(_ who: Privacy?, _ at: Date?) { model.draft?.show(part.id, to: who, from: at) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(model.file(part)?.kind(part.platform) ?? part.platform.name).font(.system(size: 13, weight: .semibold))
                Spacer()
                Button { model.draft?.parts.removeAll { $0.id == part.id } } label: { Image(systemName: "xmark") }.soft(.bare).help("Do not post to \(part.platform.name)").accessibilityLabel("Do not post to \(part.platform.name)")
            }
            let there = model.accounts.list.filter { $0.platform == part.platform }
            HStack(spacing: 8) {
                if there.isEmpty { Button("Connect an account…", action: showAccounts).soft() }
                else if there.count == 1, let a = model.account(part) {
                    Text(a.label).fixedSize(horizontal: false, vertical: true)
                } else {
                    let ids = there.map { Optional($0.id) } + (model.account(part) == nil ? [part.account] : [])
                    ShareChoice("Account", $part.account, ids) { id in there.first { $0.id == id }?.label ?? "Choose an account" }
                }
                Spacer(minLength: 4)
                if !part.platform.privacies.isEmpty { WhoSees(part: part) { show($0, $1) }.fixedSize() }
            }
            if let account = model.account(part) {
                if there.count > 1 { Text(account.label).fixedSize(horizontal: false, vertical: true) }
                if account.state != .connected { Button("Reconnect…", action: showAccounts).soft() }
            }
            if part.platform.privacies.isEmpty || part.publishAt != nil {
                Text(part.audience).foregroundStyle(part.audienceColor).fixedSize(horizontal: false, vertical: true)
            }
            if model.files.count > 1 || model.file(part) == nil && !part.file.isEmpty {
                let paths = model.files.map(\.path) + (model.file(part) == nil ? [part.file] : [])
                ShareChoice("Video", Binding { part.file } set: { model.pick($0, for: part.id) }, paths) {
                    $0.isEmpty ? "Choose a video" : ($0 as NSString).lastPathComponent
                }
                Text(part.file).quiet(11).fixedSize(horizontal: false, vertical: true)
            }
            if part.publishAt != nil {
                HStack(spacing: 8) {
                    Text("Goes public").quiet(11)
                    GoesPublic(part: part) { show($0, $1) }
                    Text("YouTube does it, even if this Mac is off").quiet(11)
                }
            }
            if part.title != nil { TextField("Its title on YouTube", text: Binding { part.title ?? "" } set: { part.title = $0 }, axis: .vertical).softInput() }
            if part.caption != nil {
                CaptionField(text: Binding { part.caption ?? "" } set: { part.caption = $0 })
            }
            HStack(spacing: 14) {
                if part.platform == .youtube {
                    Button(part.title == nil ? "Its own title" : "Use the shared title") { part.title = part.title == nil ? model.draft?.title ?? "" : nil }
                }
                Button(part.caption == nil ? "Its own caption" : "Use the shared caption") { part.caption = part.caption == nil ? model.draft?.caption ?? "" : nil }
            }
            .buttonStyle(.plain).quiet(11)
            if !part.file.isEmpty || !model.waits(model.draft?.id) { Checks(list: model.checks(part)) }
        }
        .padding(14)
        .background(Color(Theme.pane), in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
    }
}

private struct Checks: View {
    let list: [Check]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(list.enumerated()), id: \.offset) { _, c in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: c.stops ? "exclamationmark.triangle.fill" : "info.circle").foregroundStyle(Color(c.stops ? Theme.wrong : Theme.quiet))
                    Text(c.text).foregroundStyle(Color(c.stops ? Theme.text : Theme.quiet)).fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 11))
            }
        }
    }
}

private struct CaptionField: View {
    @Binding var text: String
    var body: some View { TextField("What to say with it", text: $text, axis: .vertical).lineLimit(3...).softInput() }
}

extension View {
    /// Tells the model when the beginning and the end of this page are in sight.
    func edges(of page: String, _ model: PostModel) -> some View {
        func mark(_ end: Bool) -> some View {
            let e = PostModel.Edge(page: page, end: end)
            return Color.clear.frame(height: 1)
                .onScrollVisibilityChange(threshold: 0.5) { if $0 { model.inSight.insert(e) } else { model.inSight.remove(e) } }
                .onDisappear { model.inSight.remove(e) }
        }
        return background(ReadingMarker(page: page, model: model)).overlay(alignment: .top) { mark(false) }.overlay(alignment: .bottom) { mark(true) }
    }
}

struct Thumbnail: View {
    let image: NSImage?
    let tall: Bool
    /// A square for lists, where tall and wide films stand under each other.
    var small = false
    var body: some View {
        ZStack {
            Color(Theme.stage)
            if let image { Image(nsImage: image).resizable().scaledToFill() }
        }
        .frame(width: small ? 44 : tall ? 45 : 80, height: small ? 44 : tall ? 80 : 45)
        .clipShape(.rect(cornerRadius: 6, style: .continuous))
        .accessibilityHidden(true)
    }
}

// MARK: the last look

/// Account, file, caption and privacy of everything that would go out. Its
/// button has no shortcut: sending takes the person's click.
private struct ConfirmView: View {
    var model: PostModel
    let sight: LastSight, post: Post
    let export: ExportModel

    var body: some View {
        let compact = sight.rows.count > 5
        VStack(alignment: .leading, spacing: compact ? 4 : 10) {
            Text(post.parts.count == 1 ? "Post this?" : "Post these \(post.parts.count)?").font(.system(size: 15, weight: .semibold))
            // Keep every audience in sight, even halfway through a long caption.
            VStack(spacing: compact ? 0 : 4) {
                ForEach(sight.rows, id: \.part.id) { row in
                    HStack(spacing: 8) {
                        Text(row.file.kind(row.part.platform)).fontWeight(.medium).fixedSize()
                        Text(row.account).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                        Text(row.part.audience).foregroundStyle(row.part.audienceColor).fixedSize()
                    }
                    .lineLimit(1)
                    .textSelection(.enabled)
                }
            }
            ShareReview(sight: sight, model: model, export: export).frame(height: 340)
            HStack {
                Spacer()
                Button("Go back") { model.confirming = nil }.soft().keyboardShortcut(.cancelAction)
                Button(post.parts.allSatisfy { $0.platform == .tiktok } ? "Send the draft" : "Post") { model.send([post]) }.soft(.main)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, compact ? 5 : 10)
        .frame(width: 640)
        .background(OwnWindow { model.question = $0 })
        .background(Color(Theme.ground))
        .font(.system(size: 12))
        .foregroundStyle(Color(Theme.text))
    }
}

// MARK: what became of it

private struct SentView: View {
    var model: PostModel
    let post: Post

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 12) {
                    FilmThumb(part: post.parts.first { !$0.file.isEmpty })
                    VStack(alignment: .leading, spacing: 3) {
                        Text(post.title.isEmpty ? "No title" : post.title).font(.system(size: 17, weight: .semibold))
                        Text((post.parts.compactMap(\.sent).min() ?? post.created).formatted(date: .long, time: .shortened)).quiet(11)
                    }
                    Spacer()
                    Button("Post again…") { model.again(post) }.soft(.bare)
                }
                if let who = post.sentBy {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Sent by \(who)").font(.system(size: 11)).foregroundStyle(Color(Theme.agent))
                        if let a = post.asked { Text("You said: \(a)").textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                    }
                }
                if let t = model.problem { ShareFailure(problem: t) }
                ForEach(post.parts) { SentPart(model: model, post: post, part: $0) }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .frame(maxWidth: 688, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { model.refresh() }
    }
}

private struct SentPart: View {
    var model: PostModel
    let post: Post
    let part: Part
    @State private var copied = false
    @State private var asking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: part.state.symbol).foregroundStyle(part.state.color)
                Text(part.platform.name).font(.system(size: 13, weight: .semibold))
                Text(part.accountName ?? "").quiet()
                Spacer()
                Text(part.words).foregroundStyle(part.state.color)
            }
            if let t = part.title { Text(t).fontWeight(.medium) }
            if part.state == .sending {
                HStack(spacing: 10) {
                    if let n = part.progress {
                        ProgressView(value: n)
                        Text("\(Int(n * 100))%").font(Font(Theme.digits(11))).foregroundStyle(Color(Theme.quiet))
                    } else { Text("Waiting for earlier uploads to finish."); Spacer() }
                    Button("Stop") { model.stop(part) }.soft()
                }
            }
            if part.state == .failed || part.state == .unsure {
                ShareFailure(problem: part.failure, icon: false)
            } else if let m = part.message { Text(ShareProblem.explanation(m)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            Text("\((part.file as NSString).lastPathComponent), \((part.sentAudience ?? part.audience).lowercasedFirst)").quiet(11)
            if !post.caption(part).isEmpty { Text(post.caption(part)).quiet(11).lineLimit(3).textSelection(.enabled) }
            HStack(spacing: 8) {
                if let l = part.link, let u = URL(string: l) {
                    Button("Open") { NSWorkspace.shared.open(u) }.soft()
                    Button(copied ? "Copied" : "Copy link") { copy(l) }.soft()
                }
                if part.platform == .tiktok, part.state == .waiting {
                    Button(copied ? "Copied" : "Copy caption") { copy(post.caption(part)) }.soft(.main)
                }
                if part.state == .processing || part.state == .waiting { Button("Check again") { model.refresh() }.soft() }
                switch part.state {
                case .failed: Button("Try again") { model.retry(post, part) }.soft(.main)
                case .stopped: Button("Resume") { model.retry(post, part) }.soft(.main)
                case .unsure:
                    Button("Check again") { model.check(post, part) }.soft(.main)
                    Button("Not on \(part.platform.name)? Send again…") { asking = true }.soft()
                default: EmptyView()
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(Theme.pane), in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
        .confirmationDialog("Did you look on \(part.platform.name)?", isPresented: $asking) {
            Button("It is not there. Send it again") { model.retry(post, part, isNotThere: true) }
        } message: { Text("If the video is there after all, this posts it a second time.") }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        copied = true
    }
}

// MARK: words

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}

extension Privacy {
    var words: String {
        switch self {
        case .private: "Only you"
        case .unlisted: "Anyone with the link"
        case .public: "Everyone"
        }
    }
}

extension Part {
    /// Who will see it, in a few words.
    var audience: String {
        switch platform {
        case .youtube where publishAt != nil: "Public on \(publishAt!.formatted(date: .abbreviated, time: .shortened)), private until then"
        case .youtube: "Seen by \(privacy?.words.lowercasedFirst ?? "?") (\(privacy?.rawValue ?? "?"))"
        case .instagram: "Public at once, as a Reel"
        case .tiktok: "A draft for your TikTok inbox. You post it on your phone"
        }
    }

    /// Calm only where nobody else gets to see it.
    var audienceColor: Color { Color(privacy == .private || platform == .tiktok ? Theme.soundLight : Theme.text) }

    var words: String {
        if isInLine { return "Queued" }
        if state == .posted, message == nil, let at = publishAt, at > Date() { return "Goes public \(at.formatted(date: .abbreviated, time: .shortened))" }
        return state.words(platform)
    }
}

extension Part.State {
    var symbol: String {
        switch self {
        case .draft: "pencil"
        case .sending: "arrow.up.circle"
        case .processing: "clock"
        case .waiting: "tray.full.fill"
        case .posted: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .unsure: "questionmark.circle.fill"
        case .stopped: "pause.circle"
        }
    }

    var color: Color {
        switch self {
        case .posted: Color(Theme.soundLight)
        case .failed: Color(Theme.wrong)
        case .waiting, .unsure: Color(Theme.text)
        default: Color(Theme.quiet)
        }
    }

    func words(_ p: Platform) -> String {
        switch self {
        case .draft: "Draft"
        case .sending: "Sending"
        case .processing: "\(p.name) is working on it"
        case .waiting: p == .tiktok ? "Waiting in your TikTok app" : "Waiting"
        case .posted: "Posted"
        case .failed: "Not posted"
        case .unsure: "Status unknown"
        case .stopped: "Stopped"
        }
    }
}

extension Post {
    /// The state that most needs a look.
    var worst: Part.State? {
        isDraft ? nil : [Part.State.failed, .unsure, .stopped, .sending, .processing, .waiting, .posted].first { s in parts.contains { $0.state == s } }
    }
}

extension Platform {
    /// What stops a card, away from the card: with its platform's name, once.
    func says(_ s: String) -> String { s.contains(name) ? s : "\(name): \(s)" }
}

extension VideoFile {
    /// A title to start from.
    var title: String { (name as NSString).deletingPathExtension.replacingOccurrences(of: "_", with: " ") }
    /// What becomes of it there.
    func kind(_ p: Platform) -> String { p == .youtube ? isShort ? "YouTube Short" : "YouTube video" : p.name }
    var facts: String { "\(width)×\(height), \(Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))), \(bytes.formatted(.byteCount(style: .file)))" }
}

/// Says which window a view is in.
struct OwnWindow: NSViewRepresentable {
    let tell: (NSWindow?) -> Void

    final class Marker: NSView {
        var tell: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() { tell?(window) }
    }

    func makeNSView(context: Context) -> Marker { let m = Marker(); m.tell = tell; return m }
    func updateNSView(_ m: Marker, context: Context) {}
}
