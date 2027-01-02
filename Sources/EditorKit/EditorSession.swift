import EditorCore
import Foundation

/// The result of applying commands.
public struct ApplyResult: Codable, Sendable {
    /// Revision after the change (unchanged for a dry run).
    public var revision: Int
    public var dryRun: Bool
    /// The commands as applied: times snapped and new ids filled in.
    public var applied: [StoredCommand]
    /// Sounds that could not go along with their shot and are out of step with
    /// it now, and why. Left out when there are none.
    public var stayed: String?
}

/// One step in the history of the open session.
public struct HistoryRecord: Encodable, Sendable {
    public var revision: Int
    public var op: JournalEntry.Op
    public var commands: [StoredCommand]?
    public var at: Date
    public var by: Author.Kind
    public var agent: String?
    public var title: String?
    /// The connection that made it, while the project stays open.
    var authorID: String

    enum CodingKeys: String, CodingKey { case revision, op, commands, at, by, agent, title }

    init(revision: Int, op: JournalEntry.Op, commands: [StoredCommand]?, at: Date = Date(), author: Author, title: String? = nil) {
        self.revision = revision
        self.op = op
        self.commands = commands
        self.at = at
        by = author.kind
        agent = author.name
        self.title = title
        authorID = author.id
    }
}

/// The command bus for one open project.
///
/// Every change goes through `apply`, `undo` or `redo`. Changes are ordered by
/// the actor, written to the journal before they count, and kept in an undo
/// history of whole-project states. Unchanged parts of those states share
/// storage, so a step costs only what it changed.
public actor EditorSession {
    public nonisolated let url: URL
    /// Tells this opening of a project from every other. An object's address
    /// cannot: the next session often gets the address of the one just closed.
    public nonisolated let instanceID = UUID()
    public private(set) var project: Project
    public private(set) var revision: Int

    private var store: ProjectStore
    private var undoStack: [Step] = []
    private var redoStack: [Step] = []
    private var records: [HistoryRecord] = []
    private let undoDepth: Int
    private let compactEvery: Int
    private var watchers: [UUID: AsyncStream<Int>.Continuation] = [:]

    private struct Step {
        var revision: Int        // revision the step produced
        var commands: [StoredCommand]
        var before: Project
        var after: Project
        /// A reopen can rebuild this step from the journal since the last
        /// snapshot. False for steps older than the snapshot: their undo and
        /// redo entries then carry the project themselves.
        var journaled = true
        var author = Author.person
        /// The first revision of the run of agent steps this belongs to.
        var group: Int?
        var title: String?
        var at = Date()
    }
    /// The revision the project had when it was opened: what is older has no records.
    private var openedAt = 0
    /// A run an agent announced (edit.begin) and has not added to yet.
    private var announced: [String: String] = [:]
    /// An agent's steps further apart than this are separate runs, unless it
    /// announced them as one.
    static let runGap: TimeInterval = 120

    private init(store: ProjectStore, project: Project, revision: Int, undoDepth: Int, compactEvery: Int) {
        self.url = store.url
        self.store = store
        self.project = project
        self.revision = revision
        self.undoDepth = undoDepth
        self.compactEvery = compactEvery
    }

    /// Creates a new project package.
    public static func create(at url: URL, project: Project, undoDepth: Int = 500, compactEvery: Int = 1000) throws -> EditorSession {
        let store = try ProjectStore.create(at: url, project: project)
        return EditorSession(store: store, project: project, revision: 0, undoDepth: undoDepth, compactEvery: compactEvery)
    }

    /// Opens a package, replays its journal and writes a fresh snapshot.
    public static func open(at url: URL, undoDepth: Int = 500, compactEvery: Int = 1000) async throws -> EditorSession {
        let (store, snap, entries) = try ProjectStore.open(at: url)
        try snap.project.checkSound()
        let s = EditorSession(store: store, project: snap.project, revision: snap.revision,
                              undoDepth: undoDepth, compactEvery: compactEvery)
        try await s.replay(entries)
        return s
    }

    /// Releases the project without a final snapshot, as a crash would.
    /// For tests of crash recovery.
    func abandonForTesting() {
        store.close()
    }

    /// Writes a final snapshot and releases the project.
    public func close() throws {
        for c in watchers.values { c.finish() }
        watchers.removeAll()
        try store.compact(project, revision: revision)
        store.close()
    }

    #if DEBUG
    /// Takes a closed project up again with its undo history, which its files no
    /// longer hold: for the checks of the window, which undo their steps also
    /// when another project was opened in the middle. Fails while it is open
    /// somewhere, and when it changed since.
    public func reopen() throws {
        let (store, snap, entries) = try ProjectStore.open(at: url)
        guard snap.revision == revision, entries.isEmpty else {
            store.close()
            throw EditorError(.conflict, "the project changed since it was closed")
        }
        self.store = store
        for i in undoStack.indices { undoStack[i].journaled = false }
        for i in redoStack.indices { redoStack[i].journaled = false }
    }
    #endif

    // MARK: changes

    /// Applies commands as one atomic step. With `dryRun` nothing changes and
    /// the result shows what would be applied.
    @discardableResult
    public func apply(_ commands: [any EditorCommand], ifRevision: Int? = nil, dryRun: Bool = false) throws -> ApplyResult {
        try checkCaller(ifRevision: ifRevision, dryRun: dryRun)
        guard !commands.isEmpty else { throw EditorError.invalid("no commands to apply") }
        var p = project
        var applied: [StoredCommand] = [], along: [any EditorCommand] = []
        for (i, var c) in commands.following(EditContext.current.follows, in: p).enumerated() {
            do {
                if var signed = c as? any SignedCommand {
                    let me = EditContext.current.author
                    signed.by = me.kind == .agent ? me.name ?? "Agent" : nil
                    c = signed
                }
                try c.prepare(in: p)
                try c.apply(to: &p)
            } catch var e as EditorError {
                if commands.count > 1 { e.message = "command \(i) (\(c.name)): \(e.message)" }
                throw e
            }
            applied.append(try StoredCommand(c))
            along.append(c)
        }
        try p.checkLimits()
        for a in p.media where a.layer != nil && !project.media.contains(a) { try a.checkLayer() }
        if p.media.count > project.media.count {
            // An id becomes a folder name; opening the project refuses others.
            let known = Set(project.media.map(\.id))
            for a in p.media where !known.contains(a.id) { try checkNewID(a.id) }
        }
        if dryRun { return ApplyResult(revision: revision, dryRun: true, applied: applied, stayed: along.follows.stayed) }
        try commit(.apply, commands: applied, before: project, after: p)
        return ApplyResult(revision: revision, dryRun: false, applied: applied, stayed: along.follows.stayed)
    }

    /// Refuses a caller who means another state of the project than this one.
    func checkCaller(ifRevision: Int?, dryRun: Bool) throws {
        if let ifRevision, ifRevision != revision {
            throw EditorError(.staleRevision, "the project is at revision \(revision), not \(ifRevision); read it again and retry")
        }
        if ifRevision == nil, !dryRun { try checkSeen() }
        try checkFilm(project)
    }

    public func applyStored(_ stored: [StoredCommand], ifRevision: Int? = nil, dryRun: Bool = false) throws -> ApplyResult {
        try apply(stored.map { try $0.decoded() }, ifRevision: ifRevision, dryRun: dryRun)
    }

    /// Refuses a caller whose picture of the project is out of date: someone
    /// else changed it after they last looked. A tool that also writes files
    /// asks before it touches them.
    public func checkSeen() throws {
        if let seen = EditContext.current.seen, seen < openedAt {
            throw EditorError(.staleRevision, "look at the project first (project_get, timeline_get or agent_onboard); nothing was changed")
        }
        let news = unseen()
        guard let last = news.last else { return }
        let what = news.suffix(5).map { r in "\(r.op == .apply ? (r.commands ?? []).prefix(3).map(\.name).joined(separator: ", ") : r.op.rawValue)" }.joined(separator: "; ")
        throw EditorError(.staleRevision, "\(last.by == .person ? "the person" : "another agent") changed the project since you last looked (\(what); now revision \(revision)). Nothing was changed. Read what your edit depends on again, then retry; or pass ifRevision \(revision) if it still holds")
    }

    /// Refuses an edit the person made to another film than this one is now: a
    /// key or a click is done a moment later, and a project or a version can
    /// have been opened in between. Without `p` any version of this project will do.
    public nonisolated func checkFilm(_ p: Project?) throws {
        guard let film = EditContext.current.film else { return }
        guard film.session == instanceID else { throw EditorError.otherProject }
        if let p, film.version != p.version ?? p.id { throw EditorError.invalid("Another version is open now, so nothing was changed") }
    }

    /// Changes by others that the caller has not seen, oldest first.
    public func unseen() -> [HistoryRecord] {
        let me = EditContext.current
        // Someone who has not looked yet gets the project itself, not its past.
        guard let seen = me.seen, seen >= openedAt, seen < revision else { return [] }
        return records.reversed().prefix { $0.revision > seen }.filter { $0.authorID != me.author.id }.reversed()
    }

    /// The newest change by `author` after a revision.
    public func lastChange(by author: Author, after: Int) -> Int? {
        records.reversed().prefix { $0.revision > after }.first { $0.authorID == author.id }?.revision
    }

    /// Undoes the last step; with `whole`, every step of the run it belongs
    /// to, so what an agent did in one go goes back in one go.
    @discardableResult
    public func undo(whole: Bool) throws -> Int {
        let group = undoStack.last?.group
        try undo()
        while whole, let group, undoStack.last?.group == group { try undo() }
        return revision
    }

    @discardableResult
    public func redo(whole: Bool) throws -> Int {
        let group = redoStack.last?.group
        try redo()
        while whole, let group, redoStack.last?.group == group { try redo() }
        return revision
    }

    /// The agent's next steps belong together under this title.
    public func beginRun(_ title: String) { announced[EditContext.current.author.id] = title }

    /// The run on top of the undo history, when an agent made it.
    public func agentRun() -> AgentRun? {
        guard let top = undoStack.last, top.author.kind == .agent, let group = top.group else { return nil }
        var first = undoStack.count - 1
        while first > 0, undoStack[first - 1].group == group { first -= 1 }
        // Switching versions isn't an edit to all the shots in the other cut.
        var base = top.after
        for step in undoStack[first...].reversed() {
            guard step.before.version == top.after.version else { break }
            base = step.before
        }
        let d = ProjectDiff(from: base, to: top.after)
        return AgentRun(id: group, agent: top.author.name, title: top.title, steps: undoStack.count - first,
                        clips: d.added.union(d.changed), removed: d.removed.count)
    }

    /// One actor read for the window. A notification may cover several edits.
    /// Only the uninterrupted tail of this agent's current run can still be lit.
    public struct WindowState: Sendable {
        public let project: Project, revision: Int, run: AgentRun?, last: HistoryRecord?
        public var edits: [(before: Project, after: Project, record: HistoryRecord)] = []
        /// Every step since the last look, whoever made it, oldest first.
        public let news: [HistoryRecord]
        public let undo: StepSummary?, redo: StepSummary?
    }

    public func windowState(since seen: Int?) -> WindowState {
        let last = records.last
        let ownStep = last?.by == .agent && last?.authorID == undoStack.last?.author.id
        let run = ownStep && last?.op != .undo ? agentRun() : nil
        let from = max(seen ?? openedAt, openedAt)
        var state = WindowState(project: project, revision: revision, run: run, last: last,
                                news: records.reversed().prefix { $0.revision > from }.reversed(), undo: undoStep, redo: redoStep)
        guard let run else { return state }
        for (step, record) in zip(undoStack.reversed(), records.reversed()) {
            guard record.revision > from, step.group == run.id,
                  record.by == .agent, record.authorID == step.author.id,
                  record.op == .redo || (record.op == .apply && record.revision == step.revision),
                  step.after.version == project.version else { break }
            state.edits.append((step.before, step.after, record))
            if step.before.version != project.version { break }
        }
        state.edits.reverse()
        return state
    }

    @discardableResult
    public func undo() throws -> Int {
        try checkSeen()
        try checkFilm(nil)
        let author = EditContext.current.author
        guard var step = undoStack.last else { throw EditorError.invalid("nothing to undo") }
        try store.append(step.journaled ? JournalEntry(revision: revision + 1, op: .undo, author: author)
                                        : JournalEntry(revision: revision + 1, op: .undo, commands: step.commands,
                                                       project: step.before, stepRevision: step.revision,
                                                       author: author, group: step.group, title: step.title))
        undoStack.removeLast()
        step.journaled = true
        redoStack.append(step)
        project = step.before
        revision += 1
        records.append(HistoryRecord(revision: revision, op: .undo, commands: step.commands, author: author, title: step.title))
        notify()
        try compactIfNeeded()
        return revision
    }

    @discardableResult
    public func redo() throws -> Int {
        try checkSeen()
        try checkFilm(nil)
        let author = EditContext.current.author
        guard var step = redoStack.last else { throw EditorError.invalid("nothing to redo") }
        try store.append(step.journaled ? JournalEntry(revision: revision + 1, op: .redo, author: author)
                                        : JournalEntry(revision: revision + 1, op: .redo, commands: step.commands,
                                                       project: step.after, stepRevision: step.revision,
                                                       author: author, group: step.group, title: step.title))
        redoStack.removeLast()
        step.journaled = true
        undoStack.append(step)
        project = step.after
        revision += 1
        records.append(HistoryRecord(revision: revision, op: .redo, commands: step.commands, author: author, title: step.title))
        notify()
        try compactIfNeeded()
        return revision
    }

    /// Undoes steps until the project is back to how it was at `target`.
    @discardableResult
    public func revert(to target: Int) throws -> Int {
        guard target <= revision else { throw EditorError.invalid("revision \(target) is in the future", parameter: "revision") }
        // Applied steps made after `target`, newest first.
        while let top = undoStack.last, top.revision > target {
            try undo()
        }
        if let top = undoStack.last, top.revision > target {
            throw EditorError.invalid("revision \(target) is older than the undo history", parameter: "revision")
        }
        return revision
    }

    /// A stream of revisions, one value per change (apply, undo or redo).
    /// The UI and the player rebuild from it.
    public func changes() -> AsyncStream<Int> {
        let id = UUID()
        let (stream, c) = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingNewest(1))
        watchers[id] = c
        c.onTermination = { [weak self] _ in Task { await self?.dropWatcher(id) } }
        return stream
    }

    private func dropWatcher(_ id: UUID) { watchers[id] = nil }

    private func notify() { for c in watchers.values { c.yield(revision) } }

    public var canUndo: Bool { !undoStack.isEmpty }
    /// The revision the next undo takes back: a caller that undoes only what it
    /// did itself stops at the one it began with.
    public var undoRevision: Int? { undoStack.last?.revision }
    public var canRedo: Bool { !redoStack.isEmpty }

    /// What the next whole-step undo or redo will reverse, for menu titles and tooltips.
    public struct StepSummary: Equatable, Sendable {
        public var commands: [String]
        public var by: Author.Kind
        public var agent: String?
        public var title: String?

        public init(commands: [String], by: Author.Kind, agent: String? = nil, title: String? = nil) {
            self.commands = commands
            self.by = by
            self.agent = agent
            self.title = title
        }
    }

    public var undoStep: StepSummary? { summary(of: undoStack) }
    public var redoStep: StepSummary? { summary(of: redoStack) }

    private func summary(of stack: [Step]) -> StepSummary? {
        guard let top = stack.last else { return nil }
        var first = stack.count - 1
        if let group = top.group {
            while first > 0, stack[first - 1].group == group { first -= 1 }
        }
        let commands = stack[first...].flatMap { $0.commands.map(\.name) }
        return StepSummary(commands: commands, by: top.author.kind, agent: top.author.name, title: top.title)
    }

    public func history(since: Int = 0, limit: Int = 100) -> [HistoryRecord] {
        Array(records.filter { $0.revision > since }.suffix(max(0, limit)))
    }

    // MARK: private

    private func commit(_ op: JournalEntry.Op, commands: [StoredCommand], before: Project, after: Project) throws {
        let author = EditContext.current.author
        var group: Int?, title: String?
        if author.kind == .agent {
            if let t = announced.removeValue(forKey: author.id) {
                (group, title) = (revision + 1, t)
            } else if let top = lastRunStep(of: author), let g = top.group, top.title != nil || Date().timeIntervalSince(top.at) < Self.runGap {
                (group, title) = (g, top.title)
            } else {
                group = revision + 1
            }
        }
        try store.append(JournalEntry(revision: revision + 1, op: op, commands: commands, author: author, group: group, title: title))
        revision += 1
        project = after
        undoStack.append(Step(revision: revision, commands: commands, before: before, after: after, author: author, group: group, title: title))
        if undoStack.count > undoDepth { undoStack.removeFirst(undoStack.count - undoDepth) }
        redoStack.removeAll()
        records.append(HistoryRecord(revision: revision, op: op, commands: commands, author: author, title: title))
        notify()
        try compactIfNeeded()
    }

    /// The step the author's next one goes on from. An agent that takes back
    /// its own steps to try something else is still in the same run.
    private func lastRunStep(of author: Author) -> Step? {
        guard let undone = redoStack.last else { return undoStack.last.flatMap { $0.author == author ? $0 : nil } }
        guard undone.author == author, undone.group == undoStack.last?.group || records.last?.authorID == author.id else { return nil }
        return undone
    }

    /// A journal this large is folded into the snapshot whatever its length.
    static let compactBytes = 16 << 20

    private func compactIfNeeded() throws {
        // Lines, or bytes: an undo of a step older than the snapshot carries
        // the whole project.
        if store.journalCount >= compactEvery || store.journalBytes >= Self.compactBytes { try compact() }
    }

    /// Writes a snapshot and empties the journal; the steps in memory can no
    /// longer be rebuilt from it.
    private func compact() throws {
        try store.compact(project, revision: revision)
        for i in undoStack.indices { undoStack[i].journaled = false }
        for i in redoStack.indices { redoStack[i].journaled = false }
    }

    /// Re-applies journal entries after a crash or a normal close.
    private func replay(_ entries: [JournalEntry]) throws {
        for e in entries {
            // The journal can say anything too, and undo goes back to it.
            try e.project?.checkSound()
            let author = Author(kind: e.by ?? .person, name: e.agent, id: e.by == .agent ? "before-reopen" : Author.person.id)
            guard e.revision == revision + 1 else {
                throw EditorError(.io, "journal skips from revision \(revision) to \(e.revision)")
            }
            switch e.op {
            case .apply:
                var p = project
                for c in e.commands ?? [] { try c.decoded(stored: true).apply(to: &p) }
                try p.checkSound(versions: p.versions != project.versions)
                revision += 1
                undoStack.append(Step(revision: revision, commands: e.commands ?? [], before: project, after: p,
                                      author: author, group: e.group, title: e.title, at: e.at))
                if undoStack.count > undoDepth { undoStack.removeFirst() }
                redoStack.removeAll()
                project = p
            case .undo:
                let s: Step
                if let p = e.project {
                    s = Step(revision: e.stepRevision ?? e.revision - 1, commands: e.commands ?? [], before: p, after: project,
                             author: author, group: e.group, title: e.title)
                } else {
                    guard let top = undoStack.popLast() else { throw EditorError(.io, "journal undo at revision \(e.revision) has nothing to undo") }
                    s = top
                }
                redoStack.append(s)
                project = s.before
                revision += 1
            case .redo:
                let s: Step
                if let p = e.project {
                    s = Step(revision: e.stepRevision ?? e.revision - 1, commands: e.commands ?? [], before: project, after: p,
                             author: author, group: e.group, title: e.title)
                } else {
                    guard let top = redoStack.popLast() else { throw EditorError(.io, "journal redo at revision \(e.revision) has nothing to redo") }
                    s = top
                }
                undoStack.append(s)
                project = s.after
                revision += 1
            }
            records.append(HistoryRecord(revision: revision, op: e.op, commands: e.commands, at: e.at, author: author, title: e.title))
        }
        openedAt = revision
        if !entries.isEmpty { try compact() }
    }
}
