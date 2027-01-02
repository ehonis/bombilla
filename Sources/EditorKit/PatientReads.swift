import Foundation

/// Reads from disks that may not answer: a network volume that went away holds whoever asks it for
/// minutes. A question waits no longer than `patience`, and a disk that is that late is not asked
/// again until its first answer came.
public final class PatientReads: @unchecked Sendable {
    public static let shared = PatientReads()
    private let patience: Double, lock = NSLock()
    private var late: Set<String> = []

    public init(patience: Double = 2) { self.patience = patience }

    /// The disk a path is on, by its name alone: asking the disk itself is what may take for ever.
    public static func disk(_ path: String) -> String {
        path.hasPrefix("/Volumes/") ? path.split(separator: "/").prefix(2).joined(separator: "/") : ""
    }

    private final class Answer<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: CheckedContinuation<T?, Never>?
        init(_ c: CheckedContinuation<T?, Never>) { waiting = c }
        /// Whether this was the first.
        @discardableResult func say(_ v: T?) -> Bool {
            let c = lock.withLock { () -> CheckedContinuation<T?, Never>? in defer { waiting = nil }; return waiting }
            c?.resume(returning: v)
            return c != nil
        }
    }

    /// nil when the disk did not answer in time.
    public func ask<T: Sendable>(_ disk: String, _ read: @escaping @Sendable () -> T) async -> T? {
        guard !lock.withLock({ late.contains(disk) }) else { return nil }
        return await withCheckedContinuation { c in
            let answer = Answer<T>(c)
            // Threads of their own: Swift's few are for work that does not stand still.
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let v = read()
                if !answer.say(v) { lock.withLock { _ = late.remove(disk) } }
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + patience) { [self] in
                // Late first, so the answer that comes right after takes it back.
                lock.withLock { _ = late.insert(disk) }
                if !answer.say(nil) { lock.withLock { _ = late.remove(disk) } }
            }
        }
    }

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
