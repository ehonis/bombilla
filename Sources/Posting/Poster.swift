import EditorCore
import EditorKit
import Foundation

/// What became of a part after a step.
enum Outcome: Equatable, Sendable {
    /// The platform has it and is still working on it.
    case processing(link: String?)
    case waiting(String)
    case posted(link: String?, note: String? = nil)
}

/// What the platform says about a try that may have arrived.
enum Arrival: Sendable {
    case there(Outcome)
    case notThere
    /// Nobody can say. `link`: something that could be it.
    case unknown(String, link: String? = nil)
}

/// The platform had it and wants it no more: the next try starts from nothing.
struct TurnedDown: Error { var message: String }

/// How one platform takes a video.
protocol Sender: Sendable {
    /// Sends it, or goes on where an earlier try stopped. Only called when
    /// nothing can be out yet. Marks the part `committed` before the step after which it can be.
    func send(_ job: Job) async throws -> Outcome
    /// What became of a `committed` part. Reads only.
    func look(_ job: Job) async throws -> Arrival
    /// Where a part stands that the platform has. Reads only.
    func status(_ job: Job) async throws -> Outcome
}

extension Platform {
    var sender: (any Sender)? {
        switch self {
        case .youtube: YouTubeSender()
        case .instagram: InstagramSender()
        case .tiktok: TikTokSender()
        }
    }

    public var canPost: Bool { sender != nil }
}

/// One part on its way: the file, and what must be on disk before the next step.
struct Job: Sendable {
    let post: Post
    let part: Part
    /// The size of the file as it was sent, even if it is gone by now.
    var bytes: Int64 { part.bytes ?? 0 }
    let web: any Transport
    fileprivate let accounts: Accounts
    fileprivate let book: PostBook
    /// 1; tests wait less.
    fileprivate let pace: Double
    fileprivate let meter = Meter()

    func now() throws -> Part { try book.post(post.id).parts.first { $0.id == part.id } ?? part }
    func keep(_ edit: (inout Part) -> Void) throws { try book.update(post.id, part.id, edit) }
    func remote() throws -> String { try accounts.book.account(part.account ?? "")?.remote ?? "" }
    func token() async throws -> String { try await accounts.tokens(part.account ?? "").access }
    /// Videos that other posts are known to be, by id and address. A guess is not known.
    func others() -> Set<String> { Set(book.all().flatMap(\.parts).filter { $0.id != part.id }.flatMap { [$0.remote, $0.state == .unsure ? nil : $0.link].compactMap(\.self) }) }
    func rest(_ seconds: Double) async throws { try await Task.sleep(nanoseconds: UInt64(max(0, seconds * pace) * 1e9)) }

    /// An upload address lets anyone who has it write to the upload, so it is kept like a token.
    private var secret: String { "upload.\(part.id)" }
    func address() throws -> String? { try accounts.secrets.value(secret, String.self) }
    func keep(address: String?) throws { if let address { try accounts.secrets.set(secret, address) } else { try accounts.secrets.remove(secret) } }

    /// A piece of the file, as long as it is still the file that was checked.
    func piece(_ from: Int64, _ count: Int64) throws -> Data {
        let url = URL(fileURLWithPath: part.file), changed = PostProblem(.refused, "\(url.lastPathComponent) changed or moved while it was being sent")
        func same() -> Bool { (try? VideoFile.mark(url)) == part.fingerprint }
        guard same(), let f = try? FileHandle(forReadingFrom: url) else { throw changed }
        defer { try? f.close() }
        try f.seek(toOffset: UInt64(from))
        // Asked again afterwards: it can change under the read.
        let d = try f.read(upToCount: Int(count))
        guard same() else { throw changed }
        guard let d, d.count == count else { throw PostProblem(.refused, "\(url.lastPathComponent) could not be read to its end") }
        return d
    }

    func progress(_ sent: Int64) {
        let done = min(1, Double(sent) / Double(max(1, bytes)))
        // The network tells every few kilobytes; the file is written for each percent.
        if meter.moved(to: Int(done * 100)) { try? keep { $0.progress = done } }
    }

    /// Tries again after no answer or "busy", waiting longer each time. Only for
    /// what does no harm twice.
    func patiently<T: Sendable>(_ work: () async throws -> T) async throws -> T {
        for n in 1... {
            do { return try await work() } catch let e as PostProblem where [.network, .busy].contains(e.kind) && n < 4 { try await rest(pow(3, Double(n - 1))) }
        }
        fatalError("not reached")
    }
}

private final class Meter: @unchecked Sendable {
    private let lock = NSLock()
    private var last = -1
    func moved(to n: Int) -> Bool { lock.withLock { defer { last = n }; return n != last } }
}

/// Sends posts and follows them. The app has the only one and gives it to the
/// posts under Share and to `post.send`, which asks `allow` first; other tools get a `PostBook`.
///
/// The files of posts can be written by any program, so what the person
/// approved is sealed in the Keychain, and a part goes on only as it was then.
public actor Poster {
    public nonisolated let book: PostBook
    nonisolated let accounts: Accounts
    private let pace: Double
    private var running: [String: Task<Void, Never>] = [:]
    /// Parts that go up or wait to: each platform takes one after the other, so
    /// a long queue does not share the line until every upload is too slow.
    private var line: [Platform: [String]] = [:]

    /// A second Bombilla on the same settings must not send what the first one is sending.
    private let alone: Bool
    private var hold: Int32?

    public init(accounts: Accounts, book: PostBook) { self.init(accounts: accounts, book: book, pace: 1, alone: true) }
    /// Tests start several on one folder, one after the other; only `alone` keeps them apart.
    init(accounts: Accounts, book: PostBook, pace: Double, alone: Bool = false) { (self.accounts, self.book, self.pace, self.alone) = (accounts, book, pace, alone) }
    deinit { if let hold { close(hold) } }

    private func own() throws {
        guard alone, hold == nil else { return }
        hold = book.hold()
        guard hold != nil else { throw EditorError(.conflict, "another open Bombilla does the posting. Close one of them") }
        settle()
    }

    public var isSending: Bool { !running.isEmpty }
    /// Something is not all there yet, and quitting would stop it.
    public var isUploading: Bool { running.keys.contains { id in book.all().contains { $0.parts.contains { $0.id == id && $0.state == .sending } } } }

    /// Sends exactly what the person was shown. `seen` is what stood on the
    /// screen, not what is on disk, so a draft changed meanwhile changes nothing.
    public func send(_ seen: Post) async throws { try await send([seen]) }

    /// Several at once, as the person was shown them. When one cannot go, none does.
    public func send(_ seen: [Post]) async throws { try await send(seen) { _ in } }

    /// `last` can still say no, right before the first one goes; `before` is waited for ahead of it, and can say no too.
    func send(_ seen: [Post], before: @Sendable () async throws -> Void = {}, last: ([Post]) throws -> Void) async throws {
        try own()
        guard !seen.isEmpty, Set(seen.map(\.id)).count == seen.count else { throw EditorError(.invalid, "a post is there twice") }
        // What is on its way, and its upload, goes by the part's id.
        let ids = seen.flatMap(\.parts).map(\.id), mine = Set(seen.map(\.id))
        guard Set(ids).count == ids.count, Set(book.all().filter { !mine.contains($0.id) && !$0.isDraft }.flatMap(\.parts).map(\.id)).isDisjoint(with: ids) else {
            throw EditorError(.invalid, "two posts have a part with the same id: one is a copy of the other's file. Make it as a new post")
        }
        var posts: [Post] = []
        for p in seen {
            do {
                if let t = p.twice(in: seen) { throw EditorError(.invalid, "\(t.platform.name) would get \((t.file as NSString).lastPathComponent) twice") }
                posts.append(try await checked(p))
            } catch let e as EditorError where seen.count > 1 { throw EditorError(e.code, "\(p.title): \(e.message)") }
        }
        try await before()
        // Another click can have sent one while the files were read. Nothing waits from here on.
        for p in posts { if let there = try? book.post(p.id), !there.isDraft { throw EditorError(.conflict, "this post was sent already") } }
        // All of what can go wrong for one goes first.
        try last(posts)
        for post in posts { try approve(post) }
        for post in posts {
            try book.send(post)
            accounts.forgetSeen(post.id)
            for p in post.parts { start(post, p) }
        }
    }

    /// The post as it goes out, if nothing stops it.
    private func checked(_ seen: Post) async throws -> Post {
        guard seen.isDraft, !seen.parts.isEmpty else { throw EditorError(.conflict, "this post was sent already") }
        if let there = try? book.post(seen.id), !there.isDraft { throw EditorError(.conflict, "this post was sent already") }
        var post = seen
        for i in post.parts.indices {
            let p = post.parts[i], account = try p.account.flatMap { try accounts.book.account($0) }
            guard p.platform.canPost else { throw EditorError(.invalid, "\(p.platform.name) is not available yet") }
            guard p.fingerprint != nil else { throw EditorError(.invalid, "\(p.platform.name): the file was not checked") }
            let file = try? await VideoFile.read(p.file)
            if let c = p.platform.checks(p, of: post, file: file, account: account).first(where: \.stops) { throw EditorError(.invalid, "\(p.platform.name): \(c.text)") }
            (post.parts[i].state, post.parts[i].sent, post.parts[i].accountName, post.parts[i].progress) = (.sending, Date(), account?.label, nil)
            post.parts[i].bytes = file?.bytes
            // A draft has got nowhere yet, whatever its file says.
            (post.parts[i].remote, post.parts[i].link, post.parts[i].committed, post.parts[i].arrived, post.parts[i].finished) = (nil, nil, false, nil, nil)
        }
        return post
    }

    private static func seal(_ id: String) -> String { "approved.\(id)" }

    func approve(_ post: Post) throws { try accounts.secrets.set(Self.seal(post.id), post.content) }

    /// Finds out what became of a part nobody was sure about. Never sends, whatever became of it since.
    public func check(_ id: String, _ part: String) throws {
        try own()
        let post = try book.post(id)
        if running[part] == nil, let p = post.parts.first(where: { $0.id == part }), p.state == .unsure { find(post, p) }
    }

    /// Goes on with a part that failed or stopped. One that may be out is only
    /// looked for, unless the person looked and it `isNotThere`.
    public func retry(_ id: String, _ part: String, isNotThere: Bool = false) throws {
        try own()
        guard running[part] == nil else { return }
        var post = try book.post(id)
        guard let i = post.parts.firstIndex(where: { $0.id == part }), post.parts[i].state.canRetry else { return }
        if post.parts[i].state == .unsure, !isNotThere { return try check(id, part) }
        guard try accounts.secrets.value(Self.seal(id), String.self) == post.content else {
            throw EditorError(.conflict, "this post is not the one you sent: something changed its file. Use it for a new post, and look it over")
        }
        if post.parts[i].state == .unsure { try accounts.secrets.remove("upload.\(part)") }
        let goOn: (inout Part) -> Void = { p in
            if p.state == .unsure {
                (p.committed, p.link) = (false, nil)
                // The same container is asked first, and can still say that it is out.
                if p.platform != .instagram { p.remote = nil }
            }
            (p.state, p.message, p.finished, p.passes) = (.sending, nil, nil, nil)
        }
        try book.update(id, part, goOn)
        // What was compared goes out, not what the file says by now.
        goOn(&post.parts[i])
        start(post, post.parts[i])
    }

    public func stop(_ part: String) {
        if let t = running[part] { return t.cancel() }
        // Another Bombilla was sending it and is gone.
        if (try? own()) != nil { settle() }
    }

    /// After a start: what was on its way is not any more, and nothing goes on
    /// by itself. What the platforms have is asked about.
    public func pickUp() {
        guard (try? own()) != nil else { return }
        settle()
        refresh()
    }

    private func settle() {
        for post in book.all() {
            for p in post.parts where p.state == .sending && running[p.id] == nil {
                try? book.update(post.id, p.id) {
                    ($0.state, $0.message) = $0.committed ? (.unsure, "Bombilla closed at the last step, so it may have arrived. Check again, and \(p.platform.name) is asked") : (.stopped, "Bombilla closed before this was finished. Nothing was posted")
                    $0.progress = nil
                }
            }
        }
    }

    /// Asks where everything stands that the platforms have. Sends nothing.
    public func refresh() {
        guard (try? own()) != nil else { return }
        for post in book.all() {
            for p in post.parts where [.processing, .waiting].contains(p.state) && running[p.id] == nil { follow(post, p) }
        }
    }

    private func job(_ post: Post, _ part: Part) throws -> Job {
        Job(post: post, part: post.parts.first { $0.id == part.id } ?? part, web: accounts.web, accounts: accounts, book: book, pace: pace)
    }

    /// Waits until the uploads to this platform that were there before are through.
    private func turn(_ job: Job) async throws {
        let p = job.part.platform, id = job.part.id
        if line[p]?.contains(id) != true { line[p, default: []].append(id) }
        while line[p]?.first != id { try await job.rest(0.3) }
    }

    private func leave(_ part: Part) { line[part.platform]?.removeAll { $0 == part.id } }

    private func start(_ post: Post, _ part: Part) {
        // In the order of the clicks. One that may be out is asked about first and keeps nobody waiting.
        if !part.committed { line[part.platform, default: []].append(part.id) }
        run(post, part) { job in
            guard let sender = part.platform.sender else { return }
            if try job.now().committed {
                guard try await Self.found(sender, job) == false else { return }
                try job.keep { ($0.state, $0.message) = (.sending, nil) }
            }
            try await self.turn(job)
            try job.keep { $0.progress = 0 }
            try Self.note(try await sender.send(job), job)
            await self.leave(part)
            try await Self.watch(sender, job, times: 60)
        }
    }

    private func find(_ post: Post, _ part: Part) {
        run(post, part) { job in
            guard let sender = part.platform.sender, try await Self.found(sender, job) == false else { return }
            try job.keep { ($0.state, $0.message) = (.failed, "\(part.platform.name) says it did not arrive. Try again to send it") }
        }
    }

    /// Whether it is there; nil when nobody can say, which is then on the part.
    private static func found(_ sender: any Sender, _ job: Job) async throws -> Bool? {
        switch try await job.patiently({ try await sender.look(job) }) {
        case .there(let o):
            try note(o, job)
            try await watch(sender, job, times: 60)
            return true
        case .notThere:
            try job.keep { $0.committed = false }
            return false
        case .unknown(let why, let link):
            try job.keep { ($0.state, $0.message, $0.link, $0.progress) = (.unsure, why, link, nil) }
            return nil
        }
    }

    private func follow(_ post: Post, _ part: Part) {
        run(post, part) { job in
            guard let sender = part.platform.sender else { return }
            try await Self.watch(sender, job, times: part.state == .waiting ? 1 : 30)
        }
    }

    private func run(_ post: Post, _ part: Part, _ work: @escaping @Sendable (Job) async throws -> Void) {
        let began = Date()
        running[part.id] = Task {
            // The Mac stays awake until it is through.
            let awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Sending a post")
            defer { running[part.id] = nil; leave(part); ProcessInfo.processInfo.endActivity(awake) }
            do { try await work(try job(post, part)) } catch { ended(post, part, error, since: began) }
            // Nothing is left to go on with.
            if (try? book.post(post.id))?.parts.allSatisfy({ $0.state == .posted }) == true { try? accounts.secrets.remove(Self.seal(post.id)) }
        }
    }

    /// Asks every ten seconds until there is nothing more to wait for here.
    private static func watch(_ sender: any Sender, _ job: Job, times: Int) async throws {
        for n in 0..<times {
            guard [.processing, .waiting].contains(try job.now().state) else { return }
            if n > 0 || times > 1 { try await job.rest(10) }
            do { try note(try await sender.status(job), job) } catch let e as PostProblem where [.network, .busy].contains(e.kind) { continue }
            if try job.now().state == .waiting { return }
        }
    }

    private static func note(_ o: Outcome, _ job: Job) throws {
        try job.keep { p in
            p.progress = nil
            switch o {
            case .processing(let link): (p.state, p.message, p.committed) = (.processing, nil, true); p.link = link ?? p.link
            case .waiting(let what): (p.state, p.message) = (.waiting, what)
            case .posted(let link, let note): (p.state, p.message, p.finished) = (.posted, note, Date()); p.link = link ?? p.link
            }
        }
    }

    private func ended(_ post: Post, _ part: Part, _ error: Error, since began: Date) {
        if let e = error as? PostProblem, e.kind == .signIn, let a = part.account.flatMap({ try? accounts.book.account($0) }), a.connected < began {
            try? accounts.book.update(a.id) { ($0.state, $0.problem) = (.expired, e.message) }
        }
        let name = part.platform.name, why = (error as? TurnedDown)?.message ?? (error as? PostProblem)?.message ?? (error as? EditorError)?.message ?? "it could not be sent: \(PostProblem.clean(error.localizedDescription))"
        if error is TurnedDown { try? accounts.secrets.remove("upload.\(part.id)") }
        try? book.update(post.id, part.id) { p in
            p.progress = nil
            switch error {
            case is TurnedDown: (p.state, p.message, p.finished, p.committed, p.remote, p.link) = (.failed, why, Date(), false, nil, nil)
            // The platform has it: not being able to ask changes nothing about that.
            case _ where p.state == .waiting: break
            case _ where p.state == .processing: if !(error is CancellationError) { p.message = "\(name) has it. How far it is could not be asked: \(why)" }
            // Never "not posted" when it can be out.
            case is CancellationError: (p.state, p.message) = p.committed ? (.unsure, "Stopped at the last step, so it may have arrived. Check again, and \(name) is asked") : (.stopped, "Stopped. Nothing was posted")
            case _ where p.committed: (p.state, p.message) = (.unsure, "It may have arrived: \(why). Check again, and \(name) is asked")
            default:
                (p.state, p.message, p.finished) = (.failed, why, Date())
                p.passes = (error as? PostProblem).map { [.network, .busy, .spent, .signIn].contains($0.kind) }
            }
        }
    }
}
