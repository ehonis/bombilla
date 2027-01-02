import Foundation

/// Reads from disks that may not answer: a network volume that went away holds whoever asks it for
/// minutes. A question waits no longer than `patience`, and a disk that is that late is not asked
/// again until its first answer came.
public final class PatientReads: @unchecked Sendable {
    public static let shared = PatientReads()
    private let patience: Double, lock = NSLock()
    /// The questions of each disk that got no answer in time and wait for it still.
    private var late: [String: Set<UUID>] = [:]

    public init(patience: Double = 2) { self.patience = patience }

    /// The disk a path is on, by its name alone: asking the disk itself is what may take for ever.
    public static func disk(_ path: String) -> String {
        path.hasPrefix("/Volumes/") ? path.split(separator: "/").prefix(2).joined(separator: "/") : ""
    }

    /// Whoever waits for an answer. Used under the lock, so that it is given once.
    private final class Question<T: Sendable>: @unchecked Sendable {
        let id = UUID()
        private var waiting: CheckedContinuation<T?, Never>?
        init(_ c: CheckedContinuation<T?, Never>) { waiting = c }
        func take() -> CheckedContinuation<T?, Never>? { defer { waiting = nil }; return waiting }
    }

    /// nil when the disk did not answer in time.
    public func ask<T: Sendable>(_ disk: String, _ read: @escaping @Sendable () -> T) async -> T? {
        guard lock.withLock({ late[disk] == nil }) else { return nil }
        return await withCheckedContinuation { c in
            let question = Question<T>(c)
            // Threads of their own: Swift's few are for work that does not stand still.
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let v = read()
                let asker = lock.withLock { () -> CheckedContinuation<T?, Never>? in
                    if let c = question.take() { return c }
                    // Too late for it, but the disk is back, as far as this question goes.
                    late[disk]?.remove(question.id)
                    if late[disk]?.isEmpty == true { late[disk] = nil }
                    return nil
                }
                asker?.resume(returning: v)
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + patience) { [self] in
                let asker = lock.withLock { () -> CheckedContinuation<T?, Never>? in
                    guard let c = question.take() else { return nil }
                    late[disk, default: []].insert(question.id)
                    return c
                }
                asker?.resume(returning: nil)
            }
        }
    }

    /// The same for a file, by the disk it is on.
    public func ask<T: Sendable>(file path: String, _ read: @escaping @Sendable () -> T) async -> T? { await ask(Self.disk(path), read) }

    /// Asks each of these, all those of one disk together, and leaves out what got no answer.
    public func each<T: Sendable>(_ paths: Set<String>, _ read: @escaping @Sendable (String) -> T?) async -> [String: T] {
        await withTaskGroup(of: [String: T].self) { g in
            for (disk, list) in Dictionary(grouping: paths, by: Self.disk) {
                g.addTask {
                    await self.ask(disk) {
                        var out: [String: T] = [:]
                        for p in list { out[p] = read(p) }
                        return out
                    } ?? [:]
                }
            }
            return await g.reduce(into: [:]) { all, some in all.merge(some) { a, _ in a } }
        }
    }
}

#if DEBUG
/// A disk that takes its time, for the tests: whoever reads a file in `folder` waits until then.
public enum SlowDisk {
    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var folder: String?, until = Date.distantPast
    }
    private static let box = Box()

    public static func set(_ folder: String?, until: Date = .distantPast) { box.lock.withLock { (box.folder, box.until) = (folder, until) } }
    static func wait(_ path: String) {
        let until = box.lock.withLock { box.folder.map(path.hasPrefix) == true ? box.until : nil }
        if let until, until > Date() { Thread.sleep(until: until) }
    }
}
#endif
