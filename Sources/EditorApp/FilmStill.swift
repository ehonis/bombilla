import AppKit
import EditorCore
import MediaEngine

/// A frame of the film away from the playhead, over the player: what a cut
/// under the blade would fall on, with everything on top of it and the grade.
/// It comes from the composition the player has, so nothing is built for it
/// and the playhead stays where it is.
@MainActor
final class FilmStill {
    private unowned let owner: MainWindowController
    private var wanted: Time?
    private var task: Task<Void, Never>?
    /// The time it shows, or is about to.
    private(set) var time: Time?

    init(_ owner: MainWindowController) { self.owner = owner }

    /// The newest time wins and one frame is made at a time.
    func show(_ t: Time) {
        (wanted, time) = (t, t)
        guard task == nil else { return }
        task = Task { [weak self] in
            while let self, let t = self.wanted {
                self.wanted = nil
                let image = await self.frame(t)
                if Task.isCancelled { return }
                // One that cannot be made leaves the player's own picture, not the last one.
                self.owner.playerView.showStill(image)
                self.owner.previewShown = true
            }
            if !Task.isCancelled { self?.task = nil }
        }
    }

    private func frame(_ t: Time) async -> CGImage? {
        guard let built = owner.runtime.player.built else { return nil }
        let last = built.duration - built.frameRate.frameDuration, width = owner.playerView.bounds.width * (owner.window?.backingScaleFactor ?? 2)
        return try? await FrameCapture.timelineFrame(built, at: Time.max(.zero, Time.min(t, last)), maxWidth: max(320, min(Int(width), 1280)))
    }

    /// The film was built again: the same place in the new one.
    func again() { if let time { show(time) } }

    /// Nothing more is made. What is shown stays until the preview ends.
    func stop() {
        task?.cancel()
        (wanted, time, task) = (nil, nil, nil)
    }
}
