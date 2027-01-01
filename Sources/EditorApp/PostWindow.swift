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
    private(set) var forAgents: String?
    /// Shows Share › Export.
    @ObservationIgnored var goToExport: () -> Void = {}
    /// The draft that gets the film that is exported next.
    private(set) var waiting: Post?

    private(set) var posts: [Post] = []
    /// The draft being written, which may not be on disk yet; nil while a sent post is shown.
    var draft: Post? { didSet { if draft != oldValue { save() } } }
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
    /// An agent changed the draft that is open.
    private(set) var notice: String?
    /// Parts whose video the person chose by hand.
    @ObservationIgnored private var picked: Set<String> = []
    private(set) var asking = false
    private(set) var trouble: String?
    /// Exactly what the person is asked to confirm, and what then goes out.
    var confirming: LastSight? { didSet { startReading() } }
    /// Beginnings and ends of pages that are in sight, and those that were since the page came up.
    @ObservationIgnored var inSight: Set<Edge> = []
    @ObservationIgnored private var read: Set<Edge> = []
    @ObservationIgnored private var lastInSight: Set<Edge> = []
    /// The page is another one, or longer, before the edges in sight say so.
    private func startReading() { (read, lastInSight) = ([], []) }
    /// When a tool last changed what is shown, or its size changed. A look starts over then.
    @ObservationIgnored private var changed = Date.distantPast
    @ObservationIgnored private var size: (page: String, words: CGSize)?
    func changedByTool() { startReading(); changed = Date() }
    struct Edge: Hashable { var page: String, end: Bool }

    private var saved: Post?
    private var saving: Task<Void, Never>?
    private var stamp: Date?
    private var book: PostBook { poster.book }

    init(_ poster: Poster, accounts: AccountsModel) {
        (self.poster, self.accounts, onlooker) = (poster, accounts, Onlooker(accounts.accounts))
        reload()
    }

    var sent: Post? { draft == nil ? posts.first { $0.id == shown } : nil }

    /// Looks for changes while the window is open: an agent's, or how far a post got.
    func watch() async {
        while !Task.isCancelled {
            if book.stamp != stamp { reload(); accounts.reload() }
            if showsQueue { await readQueue() }
            look()
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
    }

    /// What is in full before the person: the sheet, or the open draft as it is on disk.
    private func look() {
        let there = confirming?.posts ?? draft.flatMap { $0 == saved ? [$0] : nil } ?? []
        let any = CGEventType(rawValue: ~0)!, sight = self.sight(), front = sight.isClear, page = confirming?.id ?? draft?.id ?? ""
        // However it came to be larger, an animation that goes on after the tool is through included.
        if front, let size, size.page == page, size.words != sight.words.size { changedByTool() }
        if front { size = (page, sight.words.size) }
        // Twice in a row: the first time can still be the page as it was before a change.
        if front { read.formUnion(inSight.intersection(lastInSight)) }
        lastInSight = inSight
        let whole = read.isSuperset(of: [Edge(page: page, end: false), Edge(page: page, end: true)])
        onlooker.look(at: there.filter(accounts.letsAgents), inFront: front, inFull: whole, changed: changed, input: Date().addingTimeInterval(-CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: any)))
        let say: String? = draft.flatMap { d in
            guard accounts.letsAgents(d), !d.parts.contains(where: posts.sent) else { return nil }
            if d == saved, onlooker.has(d) { return "You have seen it, so an agent can post it when you say so" }
            if sight.hindrance == .offScreen, !accounts.letsUnseen(d) { return "Bring all of the window onto the screen, and an agent can post it when you say so" }
            return whole || accounts.letsUnseen(d) ? nil : "Scroll to its end, and an agent can post it when you say so"
        }
        if say != forAgents { forAgents = say }
    }

    /// The posts went out of sight. What the person looks at next starts from the beginning.
    func left() {
        (lastInSight, size) = ([], nil)
        onlooker.look(at: [], inFront: false, inFull: false, changed: changed, input: .distantPast)
    }

    private func reload() {
        stamp = book.stamp
        posts = book.all()
        guard let id = draft?.id, saving == nil, let there = posts.first(where: { $0.id == id }), there != saved else { return }
        if there.isDraft { notice = "\(there.by ?? "an agent") changed this draft. Look at it again.".capitalizedFirst; show(there) } else { draft = nil }
    }

    // MARK: choosing

    func new(_ paths: [String] = []) {
        guard leave() else { return }
        var p = Post()
        p.parts = parts()
        (saved, files, notice, trouble, showsQueue) = (p, [], nil, nil, false)
        (draft, shown) = (p, p.id)
        if !paths.isEmpty { Task { await add(paths) } }
    }

    /// Whether the open draft is on disk, so that something else can take its place.
    /// When it cannot be written, `trouble` says why, beside it.
    func leave() -> Bool { flush(); return draft == nil || draft == saved }

    /// One for each account that works.
    private func parts() -> [Part] {
        Platform.allCases.filter(\.canPost).compactMap { f in accounts.list.first { $0.platform == f && $0.state == .connected }.map { Part(platform: f, account: $0.id, file: "") } }
    }

    func open(_ id: String) {
        // What saving had to say is about this draft, so it stays only with it.
        if draft?.id != id { guard leave() else { return }; (notice, trouble) = (nil, nil) } else { flush() }
        guard let p = try? book.post(id) else { return }
        showsQueue = false
        show(p)
    }

    /// The post that is really shown, for an agent that asked for one.
    var inView: String? { showsQueue ? nil : draft?.id ?? sent?.id }

    private func show(_ p: Post) {
        shown = p.id
        startReading()
        guard p.isDraft else { draft = nil; return }
        (saved, draft, files) = (p, p, [])
        Task { await add(p.parts.map(\.file).filter { !$0.isEmpty }, choose: false) }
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
        Task { await add(d.parts.map(\.file), choose: false) }
    }

    func discard() {
        saving?.cancel()
        saving = nil
        if waiting?.id == draft?.id { waiting = nil }
        if let d = draft { try? book.discard(d.id); accounts.accounts.forgetSeen(d.id); showsQueue = d.isQueued }
        (draft, saved, shown, files) = (nil, nil, nil, [])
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
            (saved, trouble) = (d, nil)
        } catch { trouble = error.plain.capitalizedFirst }
        reload()
    }

    /// Reads videos and gives each platform the one of its shape.
    func add(_ paths: [String], choose: Bool = true) async {
        let id = draft?.id
        for path in paths {
            do {
                let f = try await VideoFile.read(path)
                guard draft?.id == id else { return }
                if let i = files.firstIndex(where: { $0.path == f.path }) { files[i] = f } else { files.append(f) }
                if pictures[f.fingerprint + f.path] == nil { pictures[f.fingerprint + f.path] = await Self.picture(f) }
            } catch { trouble = error.plain.capitalizedFirst }
        }
        guard draft?.id == id, var d = draft else { return }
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

    func choose() {
        let panel = NSOpenPanel()
        (panel.allowsMultipleSelection, panel.allowedContentTypes) = (true, Self.kinds)
        panel.message = "Choose the finished video. Add a vertical and a horizontal version to give each platform its own"
        guard panel.runModal() == .OK else { return }
        Task { await add(panel.urls.map(\.path)) }
    }

    /// To Share › Export, where the film is made. The draft gets the file when it is done.
    func exportFirst() {
        waiting = draft
        goToExport()
    }

    func stopWaiting() { waiting = nil }

    /// The film is made. True when a draft waited for it and has it now.
    func exported(_ path: String) async -> Bool {
        guard let id = waiting?.id else { return false }
        waiting = nil
        guard draft?.id != id else { await add([path]); return true }
        // Another draft was opened meanwhile: it goes into the file of the one that waited.
        guard let p = try? book.post(id), p.isDraft, let f = try? await VideoFile.read(path) else { return false }
        change(p) { d in for i in d.parts.indices where d.parts[i].file.isEmpty { (d.parts[i].file, d.parts[i].fingerprint) = (f.path, f.fingerprint) } }
        return true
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
        guard panel.runModal() == .OK, let path = panel.url?.path else { return }
        Task {
            await add([path], choose: false)
            guard draft?.id == d.id, let f = files.first(where: { $0.path == path }) else { return }
            (part.file, part.fingerprint) = (f.path, f.fingerprint)
            picked.insert(part.id)
            draft?.parts.append(part)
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
            if ready, let d = draft {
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
        (draft, saved, shown, files, trouble, showsQueue) = (nil, nil, nil, [], nil, true)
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
            (draft, saved, shown, files, notice, trouble, showsQueue, resting) = (nil, nil, posts.first { !$0.isDraft }?.id, [], nil, nil, false, .sent)
            reload()
        }
    }

    /// Into the queue or out of it, for the draft that is open.
    func queueDraft(_ on: Bool) {
        draft?.queue = on ? book.end : nil
        if on { openQueue() }
    }

    func leaveQueue(_ p: Post) { change(p) { $0.queue = nil } }

    func change(_ p: Post, _ edit: (inout Post) -> Void) {
        do { try book.edit(draft: p.id, edit); trouble = nil } catch { trouble = error.plain.capitalizedFirst }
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
        guard panel.runModal() == .OK else { return }
        Task { await queue(panel.urls.map(\.path)) }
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
            } catch { wrong.append("\(error)") }
        }
        trouble = wrong.isEmpty ? nil : wrong.joined(separator: "\n").capitalizedFirst
        reload()
    }

    /// Reads what is new or changed: an export under the same name, or a disk that is back.
    private func readQueue() async {
        for path in Set(queue.flatMap(\.parts).map(\.file)) where !path.isEmpty {
            if let there = known[path], there?.fingerprint == (try? VideoFile.mark(URL(fileURLWithPath: path))) { continue }
            let f = try? await VideoFile.read(path)
            known[path] = .some(f)
            if let f, pictures[f.fingerprint + f.path] == nil { pictures[f.fingerprint + f.path] = await Self.picture(f) }
        }
    }

    func queued(_ p: Part) -> VideoFile? { known[p.file] ?? nil }
    func queuedPicture(_ p: Part) -> NSImage? { queued(p).flatMap { pictures[$0.fingerprint + $0.path] } }

    /// What keeps a post of the queue from going, or nil.
    func hurdle(_ p: Post, in all: [Post]) -> String? {
        if p.parts.isEmpty { return "Choose where it goes" }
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
            for h in all { do { try await poster.retry(h.post.id, h.part.id) } catch { wrong.append("\(h.post.title): \(error)") } }
            trouble = wrong.isEmpty ? nil : wrong.joined(separator: "\n")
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
                if !showsQueue, let one = seen.first, draft == nil || draft?.id == one.id { (draft, saved, shown) = (nil, nil, one.id) }
            } catch { trouble = error.plain.capitalizedFirst }
            reload()
        }
    }

    func retry(_ post: Post, _ part: Part, isNotThere: Bool = false) {
        Task {
            do { try await poster.retry(post.id, part.id, isNotThere: isNotThere) } catch { trouble = error.plain.capitalizedFirst }
            reload()
        }
    }

    func check(_ post: Post, _ part: Part) {
        Task {
            do { try await poster.check(post.id, part.id) } catch { trouble = error.plain.capitalizedFirst }
            reload()
        }
    }

    func stop(_ part: Part) { Task { await poster.stop(part.id) } }
    func refresh() { Task { await poster.refresh() } }

    private static func picture(_ f: VideoFile) async -> NSImage? {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: f.path)))
        (g.appliesPreferredTrackTransform, g.maximumSize) = (true, CGSize(width: 240, height: 240))
        guard let (image, _) = try? await g.image(at: CMTime(seconds: min(1, f.seconds / 2), preferredTimescale: 600)) else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }
}

/// Share › Post, Queue and Sent: drafts, what was sent, and the button that sends.
struct PostView: View {
    @Bindable var model: PostModel
    let showAccounts: () -> Void
    var onPage: (PostModel.Page) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 0) {
            if model.page == .post || (model.page == .sent && model.posts.contains { !$0.isDraft }) { PostList(model: model).frame(width: 240) }
            Group {
                if model.draft != nil { DraftView(model: model, showAccounts: showAccounts).id(model.shown) }
                else if model.showsQueue { QueueView(model: model) }
                else if let p = model.sent { SentView(model: model, post: p).id(p.id) }
                else { Text(model.page == .sent ? "What you post shows here, and how far it is." : "Make a new post, or choose a draft on the left.").quiet().padding(.horizontal, 24).padding(.top, 14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(Theme.ground))
        .font(.system(size: 12))
        .foregroundStyle(Color(Theme.text))
        .task { await model.watch() }
        .onChange(of: model.page) { onPage(model.page) }
        .sheet(item: $model.confirming) { s in
            if s.posts.count == 1, let p = s.posts.first { ConfirmView(model: model, sight: s, post: p) } else { ConfirmAllView(model: model, sight: s) }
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
        if !posts.isEmpty {
            if let name { Text(name).quiet(11).padding(.horizontal, 8).padding(.top, 8) }
            ForEach(posts) { p in
                Button { model.open(p.id) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(p.title.isEmpty ? "No title" : p.title).lineLimit(1)
                        HStack(spacing: 4) {
                            if let s = p.worst { Image(systemName: s.symbol).foregroundStyle(s.color) }
                            Text(p.isDraft && p.by != nil ? "By \(p.by!)" : p.created.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(Color(p.isDraft && p.by != nil ? Theme.agent : Theme.quiet)).lineLimit(1)
                        }
                        .font(.system(size: 11))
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
    @Bindable var model: PostModel
    let showAccounts: () -> Void
    @State private var discarding = false

    private var draft: Binding<Post> { Binding { model.draft ?? Post() } set: { if model.draft != nil { model.draft = $0 } } }

    var body: some View {
        VStack(spacing: 0) {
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
                    videos
                    field("Title") { TextField("Name of the video, and its title on YouTube", text: draft.title).softInput() }
                    field("Caption") { CaptionField(text: draft.caption) }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Where it goes").quiet(11)
                        ForEach(draft.parts) { PartCard(model: model, part: $0, showAccounts: showAccounts) }
                        if !model.more.isEmpty {
                            HStack(spacing: 6) {
                                ForEach(Array(model.more.enumerated()), id: \.offset) { _, m in
                                    Button { model.add(m) } label: { Label(m.name, systemImage: "plus") }.soft()
                                }
                            }
                        }
                    }
                }
                .edges(of: model.shown ?? "", model)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .frame(maxWidth: 688, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 10) {
                Button("Discard") { discarding = true }.soft(.bare)
                Spacer()
                if let t = model.trouble { Text(t).foregroundStyle(Color(Theme.wrong)).lineLimit(2) } else if let h = model.hurdle { Text(h).quiet(11).lineLimit(2).multilineTextAlignment(.trailing) }
                else if let s = model.forAgents { Text(s).font(.system(size: 11)).foregroundStyle(Color(Theme.agent)).lineLimit(2).multilineTextAlignment(.trailing) }
                if model.draft?.isQueued == true {
                    Button("Take out of the queue") { model.queueDraft(false) }.soft()
                    Button("Done") { model.openQueue() }.soft(.main)
                } else {
                    Button("Add to the queue") { model.queueDraft(true) }.soft().disabled(!model.ready || model.asking)
                    Button(model.asking ? "Checking…" : "Look over and post…") { model.askToSend() }.soft(.main).disabled(!model.ready || model.asking)
                }
            }
            .padding(12)
            .background(Color(Theme.pane))
        }
        .confirmationDialog("Discard this draft?", isPresented: $discarding) { Button("Discard", role: .destructive) { model.discard() } }
    }

    private var videos: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Video").quiet(11)
            HStack(alignment: .top, spacing: 10) {
                ForEach(model.files, id: \.path) { f in
                    HStack(spacing: 10) {
                        Thumbnail(image: model.pictures[f.fingerprint + f.path], tall: f.isTall)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(f.name).lineLimit(1).truncationMode(.middle)
                            Text(f.facts).quiet(11).fixedSize(horizontal: false, vertical: true)
                            Button("Remove") { model.remove(f) }.buttonStyle(.plain).quiet(11)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: 260, alignment: .leading)
                    .background(Color(Theme.pane), in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
                }
            }
            HStack(spacing: 8) {
                Button(model.files.isEmpty ? "Choose a video…" : "Add another version…") { model.choose() }.soft(model.files.isEmpty ? .main : .plain)
                Button("Export the open project…") { model.exportFirst() }.soft()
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
            HStack(spacing: 8) {
                let there = model.accounts.list.filter { $0.platform == part.platform }
                if there.isEmpty { Button("Connect an account…", action: showAccounts).soft() } else {
                    Picker("Account", selection: $part.account) {
                        ForEach(there) { Text($0.label).tag(String?.some($0.id)) }
                        if model.account(part) == nil { Text("Choose an account").tag(part.account) }
                    }
                }
                if !model.files.isEmpty {
                    Picker("Video", selection: Binding { part.file } set: { model.pick($0, for: part.id) }) {
                        ForEach(model.files, id: \.path) { Text($0.name).tag($0.path) }
                        if model.file(part) == nil { Text(part.file.isEmpty ? "Choose a video" : (part.file as NSString).lastPathComponent).tag(part.file) }
                    }
                }
                if !part.platform.privacies.isEmpty { WhoSees(part: part) { show($0, $1) } }
                Spacer(minLength: 0)
            }
            .labelsHidden()
            .fixedSize(horizontal: false, vertical: true)
            if part.publishAt != nil {
                HStack(spacing: 8) {
                    Text("Goes public").quiet(11)
                    GoesPublic(part: part) { show($0, $1) }
                    Text("YouTube does it, even if this Mac is off").quiet(11)
                }
            }
            if part.title != nil { TextField("Its title on YouTube", text: Binding { part.title ?? "" } set: { part.title = $0 }).softInput() }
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
            Checks(list: model.checks(part))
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
        return overlay(alignment: .top) { mark(false) }.overlay(alignment: .bottom) { mark(true) }
    }
}

struct Thumbnail: View {
    let image: NSImage?
    let tall: Bool
    var body: some View {
        ZStack {
            Color(Theme.stage)
            if let image { Image(nsImage: image).resizable().scaledToFill() }
        }
        .frame(width: tall ? 45 : 80, height: tall ? 80 : 45)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(post.parts.count == 1 ? "Post this?" : "Post these \(post.parts.count)?").font(.system(size: 15, weight: .semibold))
            // Where it goes and who sees it stays in sight, however long a caption is.
            VStack(alignment: .leading, spacing: 10) {
                ForEach(sight.rows, id: \.part.id) { row in
                    let p = row.part
                    HStack(alignment: .top, spacing: 12) {
                        // One column for the words, whatever the shapes.
                        Thumbnail(image: row.picture, tall: row.file.isTall).frame(width: sight.rows.contains { !$0.file.isTall } ? 80 : 45)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(row.file.kind(p.platform)).fontWeight(.semibold)
                                Text(row.account).lineLimit(1)
                            }
                            Text(p.audience).foregroundStyle(p.audienceColor)
                            Text("\(row.file.name), \(row.file.facts)").quiet(11).lineLimit(2).truncationMode(.middle)
                            if let l = LastLook.length(post.caption(p)) { Text(l).font(.system(size: 11)).foregroundStyle(Color(Theme.you)) }
                        }
                    }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(sight.rows, id: \.part.id) { row in
                        let p = row.part
                        VStack(alignment: .leading, spacing: 4) {
                            Text("On \(p.platform.name), \(row.account)\(row.file.kind(p.platform) == "YouTube Short" ? ", the Short" : "")").quiet(11)
                            if p.platform == .youtube { Text(post.title(p)).fontWeight(.medium) }
                            Text(post.caption(p).isEmpty ? "No caption" : LastLook.shown(post.caption(p))).foregroundStyle(Color(post.caption(p).isEmpty ? Theme.quiet : Theme.text)).textSelection(.enabled)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .edges(of: sight.id, model)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 220)
            .background(Color(Theme.pane), in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
            HStack {
                Spacer()
                Button("Go back") { model.confirming = nil }.soft().keyboardShortcut(.cancelAction)
                Button(post.parts.allSatisfy { $0.platform == .tiktok } ? "Send the draft" : "Post") { model.send([post]) }.soft(.main)
            }
        }
        .padding(20)
        .frame(width: 480)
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
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(post.title.isEmpty ? "No title" : post.title).font(.system(size: 17, weight: .semibold))
                        Text((post.parts.compactMap(\.sent).min() ?? post.created).formatted(date: .long, time: .shortened)).quiet(11)
                    }
                    Spacer()
                    Button("Use for a new post") { model.again(post) }.soft(.bare)
                }
                if let who = post.sentBy {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Sent by \(who)").font(.system(size: 11)).foregroundStyle(Color(Theme.agent))
                        if let a = post.asked { Text("You said: \(a)").textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                    }
                }
                if let t = model.trouble { Text(t).foregroundStyle(Color(Theme.wrong)) }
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
                    } else { Text("It goes up when the videos before it are through."); Spacer() }
                    Button("Stop") { model.stop(part) }.soft()
                }
            }
            if let m = part.message { Text(m.capitalizedFirst).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            Text("\((part.file as NSString).lastPathComponent), \(part.audience.lowercasedFirst)").quiet(11)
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
                case .stopped: Button("Go on") { model.retry(post, part) }.soft(.main)
                case .unsure:
                    Button("Check again") { model.check(post, part) }.soft(.main)
                    Button("It is not there, send it again…") { asking = true }.soft()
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
    var audienceColor: Color { Color(privacy == .private || platform == .tiktok ? Theme.soundLight : Theme.you) }

    var words: String {
        if isInLine { return "In line" }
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
        case .waiting, .unsure: Color(Theme.you)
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
        case .unsure: "Not known"
        case .stopped: "Stopped"
        }
    }
}

private extension Post {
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
