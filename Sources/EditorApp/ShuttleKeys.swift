import AppKit
import AVFoundation
import EditorKit
import MediaEngine

/// Bindings decide the action. The physical key identifies its release
/// even if a modifier has since come up.
@MainActor
final class ShuttleKeys {
    private var brake: UInt16?
    private var direction: UInt16?
    private var step: Task<Void, Never>?
    private var slowRequest: Int?
    private var slow: Task<Void, Never>?
    private let player: PlayerController

    init(_ player: PlayerController) { self.player = player }

    func take(_ binding: Keymap.Binding?, code: UInt16, held: Bool) -> Bool {
        if binding?.tool == "player.toggle" { cancel() }
        guard let binding, binding.tool == "player.shuttle",
              let action = binding.args?["action"]?.stringValue.flatMap(PlayerController.Shuttle.init) else { return false }
        guard !held else { return true }
        stopChord()
        if action == .stop { brake = code }
        guard brake != nil, action == .reverse || action == .forward else {
            player.shuttle(action)
            return true
        }
        direction = code
        let forward = action == .forward
        // A tap moves immediately. Holding continues in the same direction.
        step = Task { [step, player, request = player.playRequest] in
            await step?.value
            guard player.playRequest == request else { return }
            await player.step(frames: forward ? 1 : -1)
        }
        slow = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, !Task.isCancelled else { return }
            await step?.value
            guard !Task.isCancelled else { return }
            player.shuttle(forward ? .slowForward : .slowReverse)
            slowRequest = player.playRequest
        }
        return true
    }

    func release(_ code: UInt16) {
        if code == brake { cancel() }
        else if code == direction { stopChord() }
    }

    func cancel() {
        brake = nil
        stopChord()
    }

    private func stopChord() {
        if slowRequest == player.playRequest, abs(player.player.rate) == 0.5 { player.pause() }
        slowRequest = nil
        slow?.cancel()
        slow = nil
        direction = nil
    }
}
