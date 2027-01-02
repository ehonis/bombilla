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
        /// Why one cannot be made, if so.
        let problem: EditorError?
        /// When to try that one again.
        let retry: Date
        init(_ files: [SpeedRun: URL] = [:], wanted: [URL] = [], problem: EditorError? = nil, retry: Date = .distantFuture) {
            (self.files, self.problem, self.retry) = (files, problem, retry)
            self.wanted = Set(wanted.map(\.path)).union(files.values.map(\.path))
            pending = self.wanted.count > files.count
        }
        var isWhole: Bool { files.values.allSatisfy { FileManager.default.fileExists(atPath: $0.path) } }
    }
    private struct Weak { weak var lease: Lease? }

    private let settings: UserSettingsStore?
    private var onChange: (@Sendable () async -> Void)?
    private var leases: [Weak] = []
    private var making: [String: (path: String, task: Task<Void, Error>)] = [:]
    /// What the player waits for, and how many of those are being made.
    private var queue: [(run: SpeedRun, url: URL)] = []
    private var busy = 0
    private var failures: [String: (error: EditorError, retry: Date)] = [:]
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
    static func url(_ run: SpeedRun, project: EntityID) -> URL {
        cacheRoot.appendingPathComponent(project.raw, isDirectory: true).appendingPathComponent(run.key + ".caf")
    }

    func files(_ runs: [SpeedRun], project: EntityID, need: Need) async throws -> Lease {
        let all = Dictionary(runs.map { ($0, Self.url($0, project: project)) }) { a, _ in a }
        switch need {
        case .pictures: return Lease()
        case .ready: return ready(runs, all)
        case .exact:
            // Held from the start, so making the last one cannot push out the first.
            let lease = hold(Lease(all)), before = changes
            try await withThrowingTaskGroup(of: Void.self) { group in
                var left = all.makeIterator()
                func launch() { if let (run, url) = left.next() { group.addTask { try await self.make(run, to: url) } } }
                for _ in 0..<Self.parallel { launch() }
                while try await group.next() != nil { launch() }
            }
            if changes != before { prune() }
            return lease
        }
    }

    private func ready(_ runs: [SpeedRun], _ all: [SpeedRun: URL]) -> Lease {
        var there: [SpeedRun: URL] = [:], missing: [(SpeedRun, URL)] = [], problem: EditorError?, retry = Date.distantFuture, seen = Set<SpeedRun>()
        for run in runs where seen.insert(run).inserted {
            let url = all[run]!
            if FileManager.default.fileExists(atPath: url.path) { there[run] = url; touch(url); continue }
            // Not again at every edit: it was tried a moment ago.
            if let f = failures[run.key], f.retry > Date() { (problem, retry) = (f.error, min(retry, f.retry)) } else { missing.append((run, url)) }
        }
        // What an edit made unnecessary is not made any more.
        queue = missing.map { (run: $0.0, url: $0.1) }
        pump()
        return hold(Lease(there, wanted: Array(all.values), problem: problem, retry: retry))
    }

    private func hold(_ l: Lease) -> Lease {
        leases.removeAll { $0.lease == nil }
        leases.append(Weak(lease: l))
        return l
    }

    // MARK: making them

    private func pump() {
        while busy < Self.parallel, !queue.isEmpty {
            let (run, url) = queue.removeFirst()
            busy += 1
            Task {
                do { try await self.make(run, to: url); self.untold = true } catch is CancellationError {} catch {
                    self.failures[run.key] = (error as? EditorError ?? EditorError(.io, error.localizedDescription), Date().addingTimeInterval(self.patience))
                    self.changes += 1
                    self.untold = true
                }
                await self.finished()
            }
        }
    }

    private func finished() async {
        busy -= 1
        pump()
        let idle = busy == 0 && queue.isEmpty
        // Each time rebuilds the player: once at the end, or now and then while there is much to make.
        guard untold, idle || told.timeIntervalSinceNow < -1.5 else { return }
        (untold, told) = (false, Date())
        if idle { prune() }
        await onChange?()
    }

    /// Makes one, or waits for it when it is being made already.
    private func make(_ run: SpeedRun, to url: URL) async throws {
        if let m = making[url.path] { return try await m.task.value }
        if FileManager.default.fileExists(atPath: url.path) { touch(url); return }
        let task = Task { try await MediaReads.stretching.run { try await Self.write(run, to: url) } }
        making[url.path] = (run.path, task)
        defer { making[url.path] = nil }
        do { try await task.value } catch let e as EditorError {
            throw EditorError(e.code, "the sound of \((run.path as NSString).lastPathComponent) cannot be played at \((run.speed * 100).rounded() / 100) times its speed: \(e.message)")
        }
        failures[run.key] = nil
        changes += 1
    }

    /// Whole or not at all: written beside its place, then moved there.
    private static func write(_ run: SpeedRun, to url: URL) async throws {
        let fm = FileManager.default, folder = url.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let tmp = folder.appendingPathComponent("making-\(UUID().uuidString).caf")
        defer { try? fm.removeItem(at: tmp) }
        do { try await run.write(to: tmp) } catch let e where !(e is EditorError || e is CancellationError) { throw EditorError(.io, e.localizedDescription) }
        do { try fm.moveItem(at: tmp, to: url) } catch {
            // Another Bombilla on this Mac made the same one first.
            guard fm.fileExists(atPath: url.path) else { throw error }
        }
    }

    // MARK: keeping them

    /// A disk is leaving: nothing reads from it any more.
    func letGo() async {
        queue.removeAll { Disks.isLeaving($0.run.path) }
        let reads = making.values.filter { Disks.isLeaving($0.path) }.map(\.task)
        for t in reads { t.cancel() }
        for t in reads { _ = await t.result }
    }

    /// Files in the cache of a project, for its size.
    static func cached(_ project: String) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: cacheRoot.appendingPathComponent(project, isDirectory: true), includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])) ?? []
    }

    /// Moves the files of one project or all to the Trash. The player asks for its own again.
    func clear(project: String?) async throws -> Bool {
        let target = project.map { Self.cacheRoot.appendingPathComponent($0) } ?? Self.cacheRoot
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

    /// Deletes what was not used for longest once there is too much, never what a composition plays.
    private func prune() {
        let limit = Int((settings?.current.sound ?? .init()).cacheGB * 1e9)
        let keep = held
        let projects = (try? FileManager.default.contentsOfDirectory(atPath: Self.cacheRoot.path)) ?? []
        var files = projects.flatMap(Self.cached).map { u -> (url: URL, size: Int, date: Date) in
            let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return (u, v?.fileSize ?? 0, v?.contentModificationDate ?? .distantPast)
        }
        // Left by a program that was stopped in the middle.
        for f in files where f.url.lastPathComponent.hasPrefix("making-") && f.date.timeIntervalSinceNow < -3600 { try? FileManager.default.removeItem(at: f.url) }
        files.removeAll { $0.url.lastPathComponent.hasPrefix("making-") }
        var size = files.reduce(0) { $0 + $1.size }
        for f in files.sorted(by: { $0.date < $1.date }) where size > limit && !keep.contains(f.url.path) {
            try? FileManager.default.removeItem(at: f.url)
            size -= f.size
        }
    }
}
