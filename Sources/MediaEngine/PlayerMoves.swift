import Foundation

/// Requests can finish preparing out of order. A step needs the target of
/// the preceding request, but it need not wait for that frame to decode.
@MainActor
final class PlayerMoves {
    @MainActor final class Request {
        var session: UUID?
        var absolute = false
        var pause: (() -> Void)?
        var apply: (() -> Void)?
        var done: CheckedContinuation<Void, Never>?

        func finish() {
            done?.resume()
            done = nil
            apply = nil
            pause = nil
        }
    }

    private var pending: [Request] = []
    private var landing: [Request] = []
    var decoding = false
    // The caller can return while a replacement item still owes it a frame.
    var navigation: Request?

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
                    // A newer seek may already have taken this one's place.
                    guard let i = pending.firstIndex(where: { $0 === request }) else { return }
                    guard let apply else { return cancel(request) }
                    if request.absolute {
                        // The seek supplies its own position. Earlier steps still
                        // pause playback, and all callers wait for the landing.
                        for earlier in pending.prefix(i) {
                            earlier.pause?()
                            earlier.apply = nil
                            landing.append(earlier)
                        }
                        pending.removeFirst(i)
                    }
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
        if navigation === request { navigation = nil }
        pending.removeAll { $0 === request }
        landing.removeAll { $0 === request }
        request.finish()
        drain()
    }

    func changedSession(to id: UUID?) {
        if navigation?.session != id { navigation = nil }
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
            first.pause?()
            apply()
        }
        // A tool returning tells the timeline it can release pendingSeek.
        guard pending.isEmpty, !decoding else { return }
        for request in landing { request.finish() }
        landing.removeAll(keepingCapacity: true)
    }
}
