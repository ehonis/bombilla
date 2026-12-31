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

/// It may be out: nobody can say. Never sent again without the person.
struct Unsure: Error { var message: String }

/// How one platform takes a video.
protocol Sender: Sendable {
    /// Sends it, or goes on where an earlier try stopped. Asks the platform
    /// first whenever that try may have arrived.
    func send(_ job: Job) async throws -> Outcome
    /// Where a part stands that the platform has. Reads only.
    func status(_ job: Job) async throws -> Outcome
}

extension Platform {
    var sender: (any Sender)? {
        switch self {
        case .youtube: YouTubeSender()
        case .instagram, .tiktok: nil
        }
    }

    public var canPost: Bool { sender != nil }
}

/// One part on its way: the file, and what must be on disk before the next step.
struct Job: Sendable {
    let post: Post
    let part: Part
    let bytes: Int64
    let web: any Transport
    fileprivate let accounts: Accounts
    fileprivate let book: PostBook
    /// 1; tests wait less.
    fileprivate let pace: Double

    func now() throws -> Part { try book.post(post.id).parts.first { $0.id == part.id } ?? part }
    func keep(_ edit: (inout Part) -> Void) throws { try book.update(post.id, part.id, edit) }
    func token() async throws -> String { try await accounts.tokens(part.account ?? "").access }
    func remote() throws -> String { try accounts.book.account(part.account ?? "")?.remote ?? "" }
    func rest(_ seconds: Double) async throws { try await Task.sleep(nanoseconds: UInt64(max(0, seconds * pace) * 1e9)) }

    /// An upload address lets anyone who has it write to the upload, so it is kept like a token.
    private var secret: String { "upload.\(part.id)" }
    func address() throws -> String? { try accounts.secrets.value(secret, String.self) }
    func keep(address: String?) throws { if let address { try accounts.secrets.set(secret, address) } else { try accounts.secrets.remove(secret) } }

    /// A piece of the file, as long as it is still the file that was checked.
    func piece(_ from: Int64, _ count: Int64) throws -> Data {
        let url = URL(fileURLWithPath: part.file), changed = PostProblem(.refused, "\(url.lastPathComponent) changed or moved while it was being sent. Nothing was posted. Prepare a new post with it")
        func same() -> Bool { (try? Editor.fingerprint(url)) == part.fingerprint }
        guard same(), let f = try? FileHandle(forReadingFrom: url) else { throw changed }
        defer { try? f.close() }
        try f.seek(toOffset: UInt64(from))
        // Asked again afterwards: it can change under the read.
        let d = try f.read(upToCount: Int(count))
        guard same() else { throw changed }
        guard let d, d.count == count else { throw PostProblem(.refused, "\(url.lastPathComponent) could not be read to its end") }
        return d
    }

    func progress(_ sent: Int64) { try? keep { $0.progress = min(1, Double(sent) / Double(max(1, bytes))) } }

    /// Tries again after no answer or "busy", waiting longer each time. Only for
    /// what does no harm twice.
    func patiently<T: Sendable>(_ times: Int = 4, _ work: () async throws -> T) async throws -> T {
        for n in 1... {
            do { return try await work() } catch let e as PostProblem where [.network, .busy].contains(e.kind) && n < times { try await rest(pow(3, Double(n - 1))) }
        }
        fatalError("not reached")
    }
}

/// Sends posts and follows them. Only the app makes one, and calls `send` only from
/// the button in the Post window. No tool has a way here.
public actor Poster {
    public nonisolated let book: PostBook
    private nonisolated let accounts: Accounts
    private let pace: Double
    private var running: [String: Task<Void, Never>] = [:]

    public init(accounts: Accounts, book: PostBook) { self.init(accounts: accounts, book: book, pace: 1) }
    init(accounts: Accounts, book: PostBook, pace: Double) { (self.accounts, self.book, self.pace) = (accounts, book, pace) }

    public var isSending: Bool { !running.isEmpty }
    /// Something is not all there yet, and quitting would stop it.
    public var isUploading: Bool { running.keys.contains { id in book.all().contains { $0.parts.contains { $0.id == id && $0.state == .sending } } } }

    /// Sends exactly what the person was shown. `seen` is what stood on the
    /// screen, not what is on disk, so a draft changed meanwhile changes nothing.
    public func send(_ seen: Post) async throws {
        guard seen.isDraft, !seen.parts.isEmpty else { throw EditorError(.conflict, "this post was sent already") }
        if let there = try? book.post(seen.id), !there.isDraft { throw EditorError(.conflict, "this post was sent already") }
        var post = seen
        for i in post.parts.indices {
            let p = post.parts[i], account = try p.account.flatMap { try accounts.book.account($0) }
            guard p.platform.canPost else { throw EditorError(.invalid, "\(p.platform.name) is not available yet") }
            guard p.fingerprint != nil else { throw EditorError(.invalid, "\(p.platform.name): the file was not checked") }
            let file = try? await VideoFile.read(p.file)
            if let c = p.platform.checks(p, of: post, file: file, account: account).first(where: \.stops) { throw EditorError(.invalid, "\(p.platform.name): \(c.text)") }
            (post.parts[i].state, post.parts[i].sent, post.parts[i].accountName, post.parts[i].progress) = (.sending, Date(), account?.label, 0)
        }
        // Another click may have sent it while the files were read.
        if let there = try? book.post(seen.id), !there.isDraft { throw EditorError(.conflict, "this post was sent already") }
        try book.write(post)
        for p in post.parts { start(post, p) }
    }

    /// Goes on with a part that failed or stopped. `isNotThere`: the person
    /// looked and it did not arrive, for a part nobody else can tell about.
    public func retry(_ id: String, _ part: String, isNotThere: Bool = false) throws {
        guard running[part] == nil else { return }
        let post = try book.post(id)
        guard let p = post.parts.first(where: { $0.id == part }), p.state.canRetry else { return }
        if isNotThere, p.state == .unsure {
            try accounts.secrets.remove("upload.\(part)")
            try book.update(id, part) { ($0.committed, $0.remote) = (false, nil) }
        }
        try book.update(id, part) { ($0.state, $0.message, $0.finished) = (.sending, nil, nil) }
        start(try book.post(id), p)
    }

    public func stop(_ part: String) { running[part]?.cancel() }

    /// After a start: what was on its way is not any more, and nothing goes on
    /// by itself. What the platforms have is asked about.
    public func pickUp() {
        for post in book.all() {
            for p in post.parts where p.state == .sending && running[p.id] == nil {
                try? book.update(post.id, p.id) { ($0.state, $0.message) = (.stopped, "Bombilla closed before this was finished. Go on, and it first asks \(p.platform.name) what arrived") }
            }
        }
        refresh()
    }

    /// Asks where everything stands that the platforms have. Sends nothing.
    public func refresh() {
        for post in book.all() {
            for p in post.parts where [.processing, .waiting].contains(p.state) && running[p.id] == nil { follow(post, p) }
        }
    }

    private func job(_ post: Post, _ part: Part) throws -> Job {
        let bytes = (try? FileManager.default.attributesOfItem(atPath: part.file)[.size] as? NSNumber)?.int64Value ?? 0
        return Job(post: post, part: post.parts.first { $0.id == part.id } ?? part, bytes: bytes, web: accounts.web, accounts: accounts, book: book, pace: pace)
    }

    private func start(_ post: Post, _ part: Part) {
        run(post, part) { job in
            guard let sender = part.platform.sender else { return }
            try Self.note(try await sender.send(job), job)
            try await Self.watch(sender, job, times: 60)
        }
    }

    private func follow(_ post: Post, _ part: Part) {
        run(post, part) { job in
            guard let sender = part.platform.sender else { return }
            try await Self.watch(sender, job, times: part.state == .waiting ? 1 : 30)
        }
    }

    private func run(_ post: Post, _ part: Part, _ work: @escaping @Sendable (Job) async throws -> Void) {
        running[part.id] = Task {
            // The Mac stays awake until it is through.
            let awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Sending a post")
            defer { running[part.id] = nil; ProcessInfo.processInfo.endActivity(awake) }
            do { try await work(try job(post, part)) } catch { ended(post, part, error) }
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
            case .processing(let link): (p.state, p.message) = (.processing, nil); p.link = link ?? p.link
            case .waiting(let what): (p.state, p.message) = (.waiting, what)
            case .posted(let link, let note): (p.state, p.message, p.finished) = (.posted, note, Date()); p.link = link ?? p.link
            }
        }
    }

    private func ended(_ post: Post, _ part: Part, _ error: Error) {
        // Following a part that is out already: an ended sign-in does not undo it.
        let there = (try? book.post(post.id).parts.first { $0.id == part.id }?.state) == .waiting
        if let e = error as? PostProblem, e.kind == .signIn, let a = part.account.flatMap({ try? accounts.book.account($0) }), a.connected < part.sent ?? .distantPast {
            try? accounts.book.update(a.id) { ($0.state, $0.problem) = (.expired, e.message) }
        }
        if there { return }
        try? book.update(post.id, part.id) { p in
            p.progress = nil
            switch error {
            case is CancellationError: if p.state == .sending { (p.state, p.message) = (.stopped, p.committed ? "Stopped at the last step. It may have arrived: go on, and it asks \(p.platform.name) first" : "Stopped. Nothing was posted") }
            case let u as Unsure: (p.state, p.message) = (.unsure, u.message)
            default: (p.state, p.message, p.finished) = (.failed, ((error as? PostProblem)?.message ?? (error as? EditorError)?.message ?? "it could not be sent: \(PostProblem.clean(error.localizedDescription))"), Date())
            }
        }
    }
}
