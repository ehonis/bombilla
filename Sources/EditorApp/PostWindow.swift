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
    /// The draft that gets the film that is exported next.
    private(set) var waiting: Post? { didSet { if waiting == nil { replacing = nil } } }
    /// The file that film takes the place of in it, when it is the same film made again.
    private(set) var replacing: String?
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
        return files.first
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

    private var saved: Post?
    private var saving: Task<Void, Never>?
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
            if showsQueue { await readQueue() }
            await lookAtCuts()
            await look()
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
        let there = confirming?.posts ?? draft.flatMap { $0 == saved ? [$0] : nil } ?? []
        let any = CGEventType(rawValue: ~0)!, sight = self.sight(), page = confirming?.id ?? draft?.id ?? ""
        // Sample the marked content and its clip together with the outer window.
        // A delayed layout callback could let one look count with the old sizes.
        let front: Bool
        if sight.isClear, let words = words(on: page), let scroll = words.enclosingScrollView {
            front = laidOut(page: page, words: sight.words.size, viewport: scroll.contentSize, height: words.bounds.height, accounts: accounts.list)
        } else { front = false }
        // Twice in a row: the first time can still be the page as it was before a change.
        if front { read.formUnion(inSight.intersection(lastInSight)) }
        lastInSight = inSight
        let whole = read.isSuperset(of: [Edge(page: page, end: false), Edge(page: page, end: true)])
        // One whose film is being made again is looked at when it is there.
        let here = there.filter { accounts.letsAgents($0) && !(replacing != nil && waiting?.id == $0.id) }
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
        if let waiting, !posts.contains(where: { $0.id == waiting.id && $0.isDraft && (!$0.isQueued || replacing != nil) }) { stopWaiting() }
        guard let id = draft?.id, saving == nil, let there = posts.first(where: { $0.id == id }), there != saved else { return }
        if there.isDraft { notice = "\(there.by ?? "an agent") changed this draft. Look at it again.".capitalizedFirst; show(there) } else { (draft, notice, problem) = (nil, nil, nil) }
    }

    // MARK: choosing

    func new(_ paths: [String] = []) {
        guard leave() else { return }
        var p = Post()
        p.parts = parts()
        (saved, files, notice, problem, showsQueue) = (p, [], nil, nil, false)
        (draft, shown) = (p, p.id)
        if !paths.isEmpty { Task { if draft?.id == p.id { await add(paths) } } }
    }

    /// Whether the open draft is on disk, so that something else can take its place.
    /// When it cannot be written, `problem` says why, beside it.
    func leave() -> Bool { flush(); return draft == nil || draft == saved }

    /// One for each account that works. With none yet, one for each platform: the draft keeps its
    /// video, and the account is chosen once there is one.
    private func parts() -> [Part] {
        let all = Platform.allCases.filter(\.canPost)
        let ready = all.compactMap { f in accounts.list.first { $0.platform == f && $0.state == .connected }.map { Part(platform: f, account: $0.id, file: "") } }
        return ready.isEmpty ? all.map { Part(platform: $0, file: "") } : ready
    }

    /// The person connected an account for this draft and comes back to it.
    func takeAccounts() {
        guard var d = draft else { return }
        for i in d.parts.indices where account(d.parts[i]) == nil {
            let there = accounts.list.filter { $0.platform == d.parts[i].platform && $0.state == .connected }
            if there.count == 1 { d.parts[i].account = there[0].id }
        }
        if d != draft { draft = d; changedByTool() }
    }

    func open(_ id: String) {
        // What saving had to say is about this draft, so it stays only with it.
        if draft?.id != id { guard leave() else { return }; (notice, problem) = (nil, nil) } else { flush() }
        guard let p = try? book.post(id) else { return }
        showsQueue = false
        show(p)
    }

    /// The post that is really shown, for an agent that asked for one.
    var inView: String? { showsQueue ? nil : draft?.id ?? sent?.id }

    private func show(_ p: Post) {
        shown = p.id
        changedByTool()
        guard p.isDraft else { draft = nil; return }
        (saved, draft, files) = (p, p, [])
        Task { if draft?.id == p.id { await add(p.parts.map(\.file).filter { !$0.isEmpty }, choose: false) } }
    }

    /// A new draft with everything of a post that was sent.
    func again(_ p: Post) {
        flush()
        var d = Post(title: p.title, caption: p.caption)
        d.parts = p.parts.map {
            var n = Part(platform: $0.platform, account: $0.account, file: $0.file, caption: $0.caption, privacy: $0.privacy)
            (n.title, n.publishAt) = ($0.title, $0.publishAt)
            return n
        }
        saved = nil
        (draft, shown, files) = (d, d.id, [])
        (notice, problem) = (nil, nil)
        Task { if draft?.id == d.id { await add(d.parts.map(\.file), choose: false) } }
    }

    func discard() {
        saving?.cancel()
        saving = nil
        if waiting?.id == draft?.id { waiting = nil }
        if let draft { exportFailures[draft.id] = nil }
        if let d = draft { try? book.discard(d.id); accounts.accounts.forgetSeen(d.id); showsQueue = d.isQueued }
        (draft, saved, shown, files, notice, problem) = (nil, nil, nil, [], nil, nil)
        reload()
    }

    // MARK: the draft

    private func save() {
        guard let d = draft, d != saved else { return }
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            if !Task.isCancelled { flush() }
        }
    }

    func flush() {
        saving?.cancel()
        saving = nil
        guard let d = draft, d != saved else { return }
        do {
            if let other = try book.save(draft: d, over: saved) { notice = "\(other.by ?? "an agent") changed this draft while you were in it. Yours was kept.".capitalizedFirst }
            (saved, problem) = (d, nil)
        } catch { problem = ShareProblem("Can’t save this draft. Check the settings folder and available space.", error) }
        reload()
    }

    /// Reads videos and gives each platform the one of its shape.
    func add(_ paths: [String], choose: Bool = true) async {
        guard let id = draft?.id else { return }
        let previous = files
        if choose { exportFailures[id] = nil }
        for path in paths {
            do {
                let f = try await VideoFile.read(path)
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
            assignFiles(choose: choose)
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
        for i in d.parts.indices {
            // Two cards of one channel each keep the video their title and caption are about.
            let alone = !d.parts.contains { $0.id != d.parts[i].id && $0.platform == d.parts[i].platform && $0.account == d.parts[i].account }
            if (choose && alone && !picked.contains(d.parts[i].id)) || d.parts[i].file.isEmpty { d.parts[i].file = d.parts[i].platform.pick(files, for: d.parts[i], of: d)?.path ?? "" }
            // The person is looking at the file as it is now.
            d.parts[i].fingerprint = file(d.parts[i])?.fingerprint
        }
        if d.title.isEmpty, let f = files.first { d.title = f.title }
        draft = d
    }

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
        guard let draft, !draft.isQueued else { return }
        if !posts.contains(where: { $0.id == draft.id }) { saved = nil }
        guard leave() else { return }
        waitForExport()
        goToExport()
    }

    func waitForExport() {
        guard draft?.isQueued != true else { return }
        waiting = draft
        if let draft { exportFailures[draft.id] = nil }
    }

    func exportFailed(_ why: String, for id: String?) {
        guard let id, waiting?.id == id else { return }
        waiting = nil
        exportFailures[id] = .export(why)
    }

    func stopWaiting() { waiting = nil }

    /// The same film is made again: where the post has the old file it gets the new one.
    func waitToReplace(_ old: String, in id: String) -> Bool {
        flush()
        guard let p = try? book.post(id), p.isDraft, p.parts.contains(where: { $0.file == old }) else { return false }
        exportFailures[id] = nil
        (waiting, replacing) = (p, old)
        onlooker.forget(id)
        changedByTool()
        return true
    }

    /// Whether another post that is not through yet has this file.
    func isNeeded(_ path: String, besides id: String?) -> Bool {
        posts.contains { p in p.id != id && p.parts.contains { $0.file == path && ![.posted, .waiting].contains($0.state) } }
    }

    /// Puts the new file where the old one was. Nothing seen before counts for it.
    private func replace(_ old: String, with file: VideoFile, in id: String) -> Bool {
        func put(_ d: inout Post, looking: Bool) {
            for i in d.parts.indices where d.parts[i].file == old {
                d.parts[i].file = file.path
                // In the queue, unseen, it keeps the mark of the old file: that post has to be opened and looked at again.
                if looking || !d.isQueued { d.parts[i].fingerprint = file.fingerprint }
            }
        }
        if var d = draft, d.id == id {
            if let i = files.firstIndex(where: { $0.path == old }) { files[i] = file } else { include(file) }
            put(&d, looking: true)
            draft = d
            flush()
            changedByTool()
            return true
        }
        var done = false
        do { try book.edit(draft: id) { put(&$0, looking: false); done = $0.parts.contains { $0.file == file.path } } }
        catch { exportFailures[id] = ShareProblem("Couldn’t add the film. Reopen the draft and choose the video.", error) }
        reload()
        return done
    }

    /// The film is made. True when a draft waited for it and has it now.
    func exported(_ path: String, to id: String?) async -> Bool {
        guard let id, waiting?.id == id else { return false }
        // Reading the film can take long enough to queue or discard the draft.
        let file: VideoFile
        do { file = try await VideoFile.read(path) }
        catch {
            guard waiting?.id == id else { return false }
            waiting = nil
            exportFailures[id] = ShareProblem("Can’t read the exported film. Find the file or export it again.", error)
            return false
        }
        await loadPicture(file)
        guard waiting?.id == id else { return false }
        let old = replacing
        waiting = nil
        if let old { return replace(old, with: file, in: id) }
        if draft?.id == id {
            guard draft?.isQueued == false, let stored = try? book.post(id), stored.isDraft, !stored.isQueued else { return false }
            include(file)
            assignFiles(choose: true)
            changedByTool()
            return true
        }
        // Edit only the waiting draft, under the book lock. Never clear the
        // error on the page the person opened in the meantime.
        var added = false
        do {
            try book.edit(draft: id) { d in
                guard !d.isQueued else { return }
                for i in d.parts.indices where d.parts[i].file.isEmpty {
                    (d.parts[i].file, d.parts[i].fingerprint) = (file.path, file.fingerprint)
                }
                added = d.parts.contains { $0.file == file.path }
            }
        } catch { exportFailures[id] = ShareProblem("Couldn’t add the film. Reopen the draft and choose the video.", error) }
        reload()
        return added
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
        if d.parts.allSatisfy(\.file.isEmpty) { return "Choose a video" }
        if replacing != nil, waiting?.id == d.id { return "Waiting for the export" }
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
        draft?.queue = on ? book.end : nil
        if on {
            if waiting?.id == draft?.id { stopWaiting() }
            openQueue()
        }
    }

    func leaveQueue(_ p: Post) { change(p) { $0.queue = nil } }

    func change(_ p: Post, _ edit: (inout Post) -> Void) {
        guard showsQueue else { return }
        do { try book.edit(draft: p.id, edit); problem = nil } catch { problem = ShareProblem("Can’t change the queue. Reopen the draft and try again.", error) }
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
        if replacing != nil, waiting?.id == p.id { return "Waiting for the export" }
        // The first of two stays, so only what is before it counts.
        if let t = p.twice(in: Array(all.prefix { $0.id != p.id })) { return "\(t.platform.name) gets the same video from another post in the queue" }
        let before = all.prefix { $0.id != p.id }.flatMap(\.parts).map(\.id)
        if p.parts.contains(where: { before.contains($0.id) }) { return "It is a copy of another post's file. Make it as a new post" }
        for part in p.parts {
            if part.file.isEmpty { return "\(part.platform.name): Choose a video" }
            if known[part.file] == nil { return "Reading the video…" }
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

    static func picture(_ f: VideoFile, size: CGFloat = 240) async -> NSImage? { await FilmPicture.make(f.path, size: size) }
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
                        FilmThumb(path: p.parts.first { !$0.file.isEmpty }?.file ?? "")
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
                    SharePicture(file: f).id(f.fingerprint + f.path)
                        .frame(width: min(360, g.size.width * 0.32))
                        .clipShape(.rect(cornerRadius: Theme.paneRadius))
                        .padding([.vertical, .trailing], Theme.gap)
                }
            }
        }
        .confirmationDialog("Discard this draft?", isPresented: $discarding) { Button("Discard", role: .destructive) { model.discard() } }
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
            if let t = model.draftProblem {
                ShareFailure(problem: t)
                    .padding(.horizontal, 24).padding(.vertical, 6)
                    .frame(maxWidth: 688, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 10) {
                Button("Discard") { discarding = true }.soft(.bare)
                Spacer()
                if let h = model.hurdle { Text(model.waiting?.id == model.draft?.id && export.progress != nil ? "Waiting for the export" : h).quiet(11).lineLimit(2).multilineTextAlignment(.trailing) }
                else if let s = model.forAgents { Text(s).font(.system(size: 11)).foregroundStyle(Color(Theme.agent)).lineLimit(2).multilineTextAlignment(.trailing) }
                if model.draft?.isQueued == true {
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
                        if f != large { FilmButton(file: f, image: model.pictures[f.fingerprint + f.path]) }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(f.name).fixedSize(horizontal: false, vertical: true).help(f.path)
                            Text(f.facts).quiet(11).fixedSize(horizontal: false, vertical: true)
                            Button("Remove") { model.remove(f) }.buttonStyle(.plain).quiet(11)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(Theme.pane), in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
                }
            }
            if let id = model.draft?.id, model.waiting?.id != id {
                ForEach(model.files.filter { model.cuts.changed[$0.path] != nil }, id: \.path) { f in
                    StaleLine(record: model.cuts.changed[f.path]!, export: export, post: id, file: f.path, title: model.files.count > 1 ? f.name : nil)
                }
            }
            HStack(spacing: 8) {
                if let p = export.progress, model.waiting?.id == model.draft?.id {
                    Text("Exporting \(Int(p * 100))%").monospacedDigit()
                    Button("Stop") { export.stop() }.soft()
                } else {
                    Button(model.files.isEmpty ? "Choose a video…" : "Add another version…") { model.choose() }.soft(model.files.isEmpty ? .main : .plain)
                    if export.hasProject, !export.hasCut, model.draft?.isQueued == false { Button("Add a clip in Edit") { export.edit() }.soft() }
                    if export.hasCut, model.draft?.isQueued == false { Button("Export this film…") { model.exportFirst() }.soft().disabled(export.progress != nil || export.exportingDraft != nil) }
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
            if !part.file.isEmpty || model.waiting?.id != model.draft?.id { Checks(list: model.checks(part)) }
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
            ShareReview(sight: sight, model: model).frame(height: 340)
            StaleLines(model: model, sight: sight, export: export)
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
                    FilmThumb(path: post.parts.first { !$0.file.isEmpty }?.file ?? "")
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
