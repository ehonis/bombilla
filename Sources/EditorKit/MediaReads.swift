import Foundation

/// AVAssetReader can block waiting for its own async work. Give reads their
/// own queues and suspend callers waiting for a turn, including across awaits.
public actor MediaReads {
    public static let sound = MediaReads(2)
    public static let pictures = MediaReads(3)
    public static let files = MediaReads(3)

    private final class Reader: TaskExecutor {
        private let queue = DispatchQueue(label: "media.read", qos: .utility)

        func enqueue(_ job: consuming ExecutorJob) {
            let job = UnownedJob(job)
            queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
        }
    }

    private var free: [Reader]
    private var waiting: [CheckedContinuation<Reader, Never>] = []

    private init(_ count: Int) { free = (0..<count).map { _ in Reader() } }

    public func run<T: Sendable>(_ body: @Sendable () async throws -> T) async throws -> T {
        let reader: Reader
        if let next = free.popLast() { reader = next }
        else { reader = await withCheckedContinuation { waiting.append($0) } }
        defer {
            if waiting.isEmpty { free.append(reader) }
            else { waiting.removeFirst().resume(returning: reader) }
        }
        try Task.checkCancellation()
        return try await withTaskExecutorPreference(reader, operation: body)
    }
}
