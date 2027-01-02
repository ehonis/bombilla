import AVFoundation
import EditorCore
import EditorKit
import Foundation

/// The sound of clips at another speed, each stretched once into a file of its
/// real length. Compositions play those files as they are, so nothing that
/// reads a timeline ever stretches sound: AVFoundation's own stretching came
/// out late, and differently from one read to the next (architecture, "Speed").
///
/// The files are a cache: they can be deleted at any time and are made again.
public actor StretchedSounds {
    /// How much of this a composition needs.
    public enum Need: Sendable {
        /// Only its pictures are looked at: sped clips stay silent.
        case pictures
        /// What there is now; the rest is made in the background (the player).
        case ready
        /// All of it, waiting for what is missing (export, loudness).
        case exact
    }

    /// The files a composition plays. They are kept for as long as it lives,
    /// and so are the ones it still waits for once they are made.
    final class Lease: Sendable {
        let files: [SpeedRun: URL]
        let wanted: Set<String>
        /// Some were not there yet.
        let pending: Bool
        /// Why some cannot be made, if so.
        let problems: [SpeedRun: SoundFailure]
        /// Keeps other programs from deleting them.
        private let lock: FolderLock?

        init(_ files: [SpeedRun: URL] = [:], wanted: [URL] = [], problems: [SpeedRun: SoundFailure] = [:], lock: FolderLock? = nil) {
            (self.files, self.problems, self.lock) = (files, problems, lock)
            self.wanted = Set(wanted.map(\.path)).union(files.values.map(\.path))
            pending = self.wanted.count > files.count
        }

        var isWhole: Bool { files.allSatisfy { $0.isHeld(by: $1) } }
    }
    private struct Weak { weak var lease: Lease? }
    private struct WeakLock { weak var lock: FolderLock? }

    /// One being made, and how many wait for it: nobody left, it stops.
    private struct Making {
        var path: String
        var task: Task<Void, Error>
        var waiting = 0
        var cancelled = false
    }

    private let settings: UserSettingsStore?
    private var onChange: (@Sendable () async -> Void)?
    private var leases: [Weak] = []
    private var locks: [String: WeakLock] = [:]
    private var making: [String: Making] = [:]
    /// What the player waits for, and how many of those are being made.
    private var queue: [(run: SpeedRun, url: URL)] = []
    private var busy = 0
    private var failures: [String: (run: SpeedRun, url: URL, why: SoundFailure, retry: Date)] = [:]
    private var discarded: Set<String> = []
    private var retrying: Task<Void, Never>?
    /// How long what failed is left alone.
    private var patience = 30.0
    private var untold = false
    private var told = Date.distantPast
    /// Goes up whenever files came or went, or could not be made: a composition built before may be old.
    private(set) var changes = 0

    static let parallel = 3

    public init(settings: UserSettingsStore? = nil) { self.settings = settings }

    /// Called when the player can play more than it does.
    public func setOnChange(_ f: @escaping @Sendable () async -> Void) { onChange = f }
    func setPatience(_ seconds: Double) { patience = seconds }

    public static var cacheRoot: URL { Caches.folder("sound") }
    static func folder(_ project: String) -> URL { cacheRoot.appendingPathComponent(project, isDirectory: true) }
    static func url(_ run: SpeedRun, project: EntityID) -> URL { folder(project.raw).appendingPathComponent(run.key + ".caf") }

    func files(_ runs: [SpeedRun], project: EntityID, need: Need) async throws -> Lease {
        if need == .pictures { return Lease() }
        // Nobody deletes what is found from here on.
        let lock = runs.isEmpty ? nil : lock(project.raw)
        let all = Dictionary(runs.map { ($0, Self.url($0, project: project)) }) { a, _ in a }
        if need == .ready { return ready(runs, all, lock) }
        // Held from the start, so making the last one cannot push out the first.
        let lease = hold(Lease(all, lock: lock)), before = changes
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                var left = all.makeIterator()
                func launch() { if let (run, url) = left.next() { _ = group.addTaskUnlessCancelled { try await self.make(run, to: url) } } }
                for _ in 0..<Self.parallel { launch() }
                while try await group.next() != nil { launch() }
            }
        } catch let e as SoundFailure { throw e.error }
        try Task.checkCancellation()
        if changes != before { prune() }
        return lease
    }

    private func ready(_ runs: [SpeedRun], _ all: [SpeedRun: URL], _ lock: FolderLock?) -> Lease {
        var there: [SpeedRun: URL] = [:], missing: [(run: SpeedRun, url: URL)] = [], problems: [SpeedRun: SoundFailure] = [:], seen = Set<SpeedRun>()
        for run in runs where seen.insert(run).inserted {
            let url = all[run]!
            if run.isHeld(by: url) { there[run] = url; touch(url) }
            // Not again at every edit: it was tried a moment ago, and will be.
            else if let f = failures[run.key] { problems[run] = f.why }
            else { missing.append((run, url)) }
        }
        // What an edit made unnecessary is not made any more.
        queue = missing
        pump()
        if !problems.isEmpty { retryLater() }
        return hold(Lease(there, wanted: Array(all.values), problems: problems, lock: lock))
    }

    private func hold(_ l: Lease) -> Lease {
        leases.removeAll { $0.lease == nil }
        leases.append(Weak(lease: l))
        return l
    }

    private func lock(_ project: String) -> FolderLock? {
        let folder = Self.folder(project)
        if let l = locks[project]?.lock, l.isFor(folder) { return l }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let l = FolderLock(folder)
        locks = locks.filter { $0.value.lock != nil }
        locks[project] = WeakLock(lock: l)
        return l
    }

    // MARK: making them

    private func pump() {
        // Each time the player is told it is rebuilt: once when all is there, or now and then while there is much to make.
        if busy == 0, !queue.isEmpty { told = Date() }
        while busy < Self.parallel, !queue.isEmpty {
            let (run, url) = queue.removeFirst()
            busy += 1
            _ = Task<Void, Never> {
                do { try await self.make(run, to: url); self.untold = true } catch is CancellationError {} catch {
                    let why = error as? SoundFailure ?? SoundFailure(kind: .source, error: EditorError(.io, error.localizedDescription))
                    if self.failures[run.key]?.why != why { self.changes += 1; self.untold = true }
                    self.failures[run.key] = (run, url, why, Date().addingTimeInterval(self.patience))
                    self.retryLater()
                }
                await self.finished()
            }
        }
    }

    private func finished() async {
        busy -= 1
        pump()
        let idle = busy == 0 && queue.isEmpty
        guard untold, idle || told.timeIntervalSinceNow < -3 else { return }
        (untold, told) = (false, Date())
        if idle { prune() }
        await onChange?()
    }

    /// What failed is tried again for as long as a composition wants it, so
    /// its sound comes back when the disk has room or the file is there.
    private func retryLater() {
        guard retrying == nil else { return }
        retrying = Task<Void, Never> { [weak self, patience] in
            try? await Task.sleep(nanoseconds: UInt64(patience * 1e9))
            await self?.tryAgain()
        }
    }

    private func tryAgain() {
        retrying = nil
        let held = held
        for (key, f) in failures where f.retry <= Date() {
            if !held.contains(f.url.path) { failures[key] = nil }
            else if !queue.contains(where: { $0.url == f.url }) { queue.append((f.run, f.url)) }
        }
        pump()
        if !failures.isEmpty { retryLater() }
    }

    /// Makes one, or waits for it when it is being made already. When the one
    /// who waits is cancelled it goes on only if somebody else waits as well.
    private func make(_ run: SpeedRun, to url: URL) async throws {
        let id = url.path
        while let m = making[id], m.cancelled { _ = await m.task.result }
        try Task.checkCancellation()
        if making[id] == nil {
            if run.isHeld(by: url) { touch(url); return }
            making[id] = Making(path: run.path, task: Task<Void, Error> {
                defer { self.making[id] = nil }
                do { try await MediaReads.stretching.run { try await Self.write(run, to: url) } } catch let e where !(e is CancellationError) { throw Self.named(e, run) }
                self.failures[run.key] = nil
                self.changes += 1
            })
        }
        making[id]!.waiting += 1
        let task = making[id]!.task
        try await withTaskCancellationHandler { try await task.value } onCancel: { _ = Task<Void, Never> { await self.leave(id, task) } }
    }

    private func leave(_ id: String, _ task: Task<Void, Error>) {
        guard making[id]?.task == task else { return }
        making[id]!.waiting -= 1
        if making[id]!.waiting == 0 { stop(id) }
    }

    private func stop(_ id: String) {
        making[id]!.cancelled = true
        making[id]!.task.cancel()
    }

    private static func named(_ error: Error, _ run: SpeedRun) -> SoundFailure {
        var f = error as? SoundFailure ?? SoundFailure(kind: .source, error: error as? EditorError ?? EditorError(.io, error.localizedDescription))
        // Share knows a full disk by its exact words.
        guard f.kind != .space else { return f }
        f.error = EditorError(f.error.code, "the sound of \((run.path as NSString).lastPathComponent) cannot be made at \((run.speed * 100).rounded() / 100) times its speed: \(f.error.message)")
        return f
    }

    /// Whole or not at all: written beside its place, then moved there.
    private static func write(_ run: SpeedRun, to url: URL) async throws {
        let fm = FileManager.default, folder = url.deletingLastPathComponent()
        let tmp = folder.appendingPathComponent("making-\(UUID().uuidString).caf")
        defer { try? fm.removeItem(at: tmp) }
        do { try fm.createDirectory(at: folder, withIntermediateDirectories: true) } catch { throw SoundFailure.saving(error, in: folder, needs: 0) }
        try await run.write(to: tmp)
        // A file that is still being copied or recorded.
        guard FileStamp(run.path)?.text == run.stamp else { throw EditorError(.io, "the file changed while it was read; try again") }
        guard run.isHeld(by: tmp) else { throw SoundFailure.saving(EditorError(.io, "the file came out too short"), in: folder, needs: run.bytes) }
        // One of the wrong length is in the way, or another Bombilla on this Mac made the same one first.
        guard rename(tmp.path, url.path) == 0 else { throw SoundFailure.saving(NSError(domain: NSPOSIXErrorDomain, code: Int(errno)), in: folder, needs: 0) }
    }

    // MARK: keeping them

    /// Files that look right and cannot be opened: away with them.
    /// The first time each is made again at once, after that like any that failed.
    func discard(_ bad: [SpeedRun], project: EntityID) {
        for run in bad {
            let url = Self.url(run, project: project)
            try? FileManager.default.removeItem(at: url)
            if !discarded.insert(run.key).inserted { failures[run.key] = (run, url, Self.unopenable(run), Date().addingTimeInterval(patience)) }
        }
        changes += 1
    }

    static func unopenable(_ run: SpeedRun) -> SoundFailure {
        named(SoundFailure(kind: .cache, error: EditorError(.io, "the file made for it in \(cacheRoot.path) cannot be opened")), run)
    }

    /// A disk is leaving: nothing reads from it any more.
    func letGo() async {
        queue.removeAll { Disks.isLeaving($0.run.path) }
        let reads = making.filter { Disks.isLeaving($0.value.path) }
        for id in reads.keys { stop(id) }
        for m in reads.values { _ = await m.task.result }
    }

    /// Files in the cache of a project, for its size.
    static func cached(_ project: String) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder(project), includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])) ?? []
    }

    /// Moves the files of one project or all to the Trash. The player asks for its own again.
    func clear(project: String?) async throws -> Bool {
        let target = project.map(Self.folder) ?? Self.cacheRoot
        guard FileManager.default.fileExists(atPath: target.path) else { return false }
        try FileManager.default.trashItem(at: target, resultingItemURL: nil)
        changes += 1
        await onChange?()
        return true
    }

    /// Used last, for `prune`. Once an hour is enough.
    private func touch(_ url: URL) {
        guard let d = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, d.timeIntervalSinceNow < -3600 else { return }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    /// Files some composition plays or waits for, and those being made.
    var held: Set<String> { Set(leases.compactMap(\.lease).flatMap(\.wanted)).union(making.keys) }

    /// Deletes what was not used for longest once there is too much, never
    /// what a composition plays, in this program or another: those are in
    /// folders somebody else has locked, which are left alone.
    func prune(in only: Set<String>? = nil) {
        let limit = UserSettings.cacheBytes((settings?.current.sound ?? .init()).cacheGB), keep = held
        let root = open(Self.cacheRoot.path, O_RDONLY | O_CLOEXEC)
        guard root >= 0 else { return }
        defer { close(root) }
        // One at a time: taking a lock for oneself lets go of it for a moment.
        guard flock(root, LOCK_EX | LOCK_NB) == 0 else { return }
        let projects = ((try? FileManager.default.contentsOfDirectory(atPath: Self.cacheRoot.path)) ?? []).filter { only?.contains($0) ?? true }
        var files = projects.flatMap { p in
            Self.cached(p).map { u -> (url: URL, project: String, size: Int, date: Date) in
                let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                return (u, p, v?.fileSize ?? 0, v?.contentModificationDate ?? .distantPast)
            }
        }
        // Left by a program that was stopped in the middle.
        for f in files where f.url.lastPathComponent.hasPrefix("making-") && f.date.timeIntervalSinceNow < -3600 { try? FileManager.default.removeItem(at: f.url) }
        files.removeAll { $0.url.lastPathComponent.hasPrefix("making-") }
        var size = files.reduce(0) { $0 + $1.size }
        files.removeAll { keep.contains($0.url.path) }
        files.sort { $0.date < $1.date }
        var alone: [String: Bool] = [:], own: [FolderLock] = [], others: [FolderLock] = []
        for f in files where size > limit {
            if alone[f.project] == nil {
                let folder = Self.folder(f.project)
                if let mine = locks[f.project]?.lock, mine.isFor(folder) { own.append(mine); alone[f.project] = mine.alone() }
                else if let other = FolderLock(folder) { others.append(other); alone[f.project] = other.alone() }
            }
            guard alone[f.project] == true else { continue }
            try? FileManager.default.removeItem(at: f.url)
            size -= f.size
        }
        for l in own { l.share() }
    }
}
