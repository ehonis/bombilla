import Foundation

/// Waiting for a program without a thread that waits with it.
///
/// `waitUntilExit` runs a run loop. On a thread of Swift's pool that loop now
/// and then misses the end of a program that has already ended, and waits for
/// ever. So the end is asked for, a few times a second.
extension Process {
    /// How long a program has to stop by itself before it is killed.
    static let grace = 3.0
    /// How long the output is followed after the program's end. A child it left may keep it open for ever.
    static let rest = 1.0

    /// Waits for the program's end, taking its output as it comes, and returns its exit code.
    /// It is stopped at the limit and when the task is cancelled, and the call comes back also if it does not listen.
    func finish(within limit: Double = .infinity, reading output: ProcessOutput? = nil) async -> Int32 {
        let started = Date()
        var stopped: Date?, ended: Date?
        while true {
            // Asked before the output is read: what an ended program wrote is in the pipe by now.
            let running = isRunning
            let got = output?.take() ?? false
            if running {
                if let stopped {
                    if -stopped.timeIntervalSinceNow > Self.grace + 2 { return SIGKILL }   // not even killed: stuck in the system
                } else if Task.isCancelled || -started.timeIntervalSinceNow > limit {
                    stopped = Date()
                    stop()
                }
            } else {
                ended = ended ?? Date()
                if output?.closed ?? true || Task.isCancelled || -ended!.timeIntervalSinceNow > Self.rest { return terminationStatus }
            }
            // A cancelled task does not sleep; this wait must.
            await withCheckedContinuation { c in DispatchQueue.global().asyncAfter(deadline: .now() + (got ? 0.002 : 0.03)) { c.resume() } }
        }
    }

    /// Asks the program to stop, and kills what is left of it after a grace.
    func stop() {
        let id = processIdentifier, me = Unchecked(self)
        // Foundation gives each program a group of its own, which its children share. Any other group is not ours to kill.
        let leads = getpgid(id) == id
        terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.grace) {
            if leads { kill(-id, SIGKILL) } else if me.value.isRunning { kill(id, SIGKILL) }
        }
    }
}

/// What a program writes, taken by the one who waits for it and by nobody else. Reading never waits.
final class ProcessOutput {
    let pipe = Pipe()
    private(set) var data = Data()
    /// Nobody can write to it any more.
    private(set) var closed = false

    init() {
        let fd = pipe.fileHandleForReading.fileDescriptor
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    }

    /// Takes what is there, at most 1 MB (a pipe holds far less) so a program that never stops writing can still be stopped.
    /// False if there was nothing.
    func take() -> Bool {
        let fd = pipe.fileHandleForReading.fileDescriptor, before = data.count
        withUnsafeTemporaryAllocation(byteCount: 65_536, alignment: 1) { b in
            for _ in 0..<16 where !closed {
                let n = read(fd, b.baseAddress!, b.count)
                if n > 0 { data.append(contentsOf: b[..<n]); continue }
                if n < 0, errno == EINTR { continue }
                closed = n == 0 || errno != EAGAIN
                break
            }
        }
        return data.count > before
    }
}
