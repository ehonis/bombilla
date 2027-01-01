import Foundation

/// Requests can finish preparing out of order. A step needs the target of
/// the preceding request, but it need not wait for that frame to decode.
@MainActor
final class PlayerMoves {
    @MainActor final class Request {
        var session: UUID?
        var apply: (() -> Void)?
        var done: CheckedContinuation<Void, Never>?

        func finish() {
            done?.resume()
            done = nil
            apply = nil
        }
    }

    private var pending: [Request] = []
    private var landing: [Request] = []
    var decoding = false

    /// Returns whether the request found an open project.
    func run(_ prepare: @escaping @MainActor (Request) async -> (() -> Void)?) async -> Bool {
        guard !Task.isCancelled else { return false }
        let request = Request()
        pending.append(request)
        await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                request.done = done
                Task.immediate { @MainActor in
                    guard request.done != nil else { return }
                    let apply = await prepare(request)
                    guard request.done != nil else { return }
                    guard let apply else { return cancel(request) }
                    request.apply = apply
                    drain()
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancel(request) }
        }
        return request.session != nil
    }

    // A cancelled scrub may still be waiting on a shared rebuild.
    private func cancel(_ request: Request) {
        pending.removeAll { $0 === request }
        landing.removeAll { $0 === request }
        request.finish()
        drain()
    }

    func changedSession(to id: UUID?) {
        func obsolete(_ r: Request) -> Bool {
            guard id == nil || (r.session != nil && r.session != id) else { return false }
            r.finish()
            return true
        }
        pending.removeAll(where: obsolete)
        landing.removeAll(where: obsolete)
        drain()
    }

    func drain() {
        while let first = pending.first, let apply = first.apply {
            pending.removeFirst()
            first.apply = nil
            landing.append(first)
            apply()
        }
        // A tool returning tells the timeline it can release pendingSeek.
        guard pending.isEmpty, !decoding else { return }
        for request in landing { request.finish() }
        landing.removeAll(keepingCapacity: true)
    }
}
