import AppKit
import AVFoundation
import EditorCore
import EditorKit
import MediaEngine

/// Draws a green picture, and nothing at all until it is let: a new item whose first picture takes
/// as long as the test wants, and which nobody takes for the one before.
private final class GreenCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    nonisolated(unsafe) private static var waiting: [AVAsynchronousVideoCompositionRequest]?
    private static let lock = NSLock()
    let sourcePixelBufferAttributes: [String: any Sendable]? = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    func renderContextChanged(_ c: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        let held = Self.lock.withLock { () -> Bool in
            Self.waiting?.append(request)
            return Self.waiting != nil
        }
        if !held { Self.draw(request) }
    }

    private static func draw(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let picture = request.renderContext.newPixelBuffer() else { return request.finishCancelledRequest() }
        CVPixelBufferLockBaseAddress(picture, [])
        var green: UInt32 = 0xFF00_C000
        if let base = CVPixelBufferGetBaseAddress(picture) { memset_pattern4(base, &green, CVPixelBufferGetBytesPerRow(picture) * CVPixelBufferGetHeight(picture)) }
        CVPixelBufferUnlockBaseAddress(picture, [])
        request.finish(withComposedVideoFrame: picture)
    }

    /// Whether the new item wants its first picture.
    static var isAsked: Bool { lock.withLock { waiting?.isEmpty == false } }
    static func stop() { lock.withLock { waiting = waiting ?? [] } }
    static func go() {
        let all = lock.withLock { defer { waiting = nil }; return waiting ?? [] }
        all.forEach(draw)
    }
}

/// An edit gives the player a new item, and the last picture stays until that has one of its own.
/// What is on the screen is compared, as the window server has it.
extension MainWindowController {
    /// The middle of the picture, red, green and blue up to 255.
    private func middle(of view: PlayerView) -> [Int]? {
        guard let w = view.window, let image = windowServerPicture(w) else { return nil }
        let scale = CGFloat(image.width) / w.frame.width, r = view.pictureRect, side: CGFloat = 16
        let at = view.convert(NSPoint(x: r.midX, y: r.midY), to: nil)
        let area = CGRect(x: (at.x - side / 2) * scale, y: (w.frame.height - at.y - side / 2) * scale, width: side * scale, height: side * scale)
        var rgba = [UInt8](repeating: 0, count: 4)
        guard let part = image.cropping(to: area), let c = CGContext(data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.interpolationQuality = .high
        c.draw(part, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return rgba.prefix(3).map { Int($0) }
    }

    func testPictureSwap(_ check: (String, Bool, String) -> Void) async throws {
        let player = runtime.player
        // Not on a cut: a split there changes nothing, and the player keeps its item.
        guard let clip = project?.tracks.first(where: { $0.kind == .main })?.clips.first else { return check("A film to edit", false, "no clip") }
        let at = clip.start.seconds + clip.duration.seconds / 4, cut = clip.start.seconds + clip.duration.seconds / 2
        defer { GreenCompositor.go(); player.onItem = nil; player.pause() }
        for (name, playing, full) in [("An edit keeps the picture until the next one is there", false, false),
                                      ("  also while the film plays", true, false), ("  also in the full-screen picture", false, true)] {
            player.onItem = nil
            player.pause()
            _ = try await call("player.seek", ["time": .number(at)])
            if full { try showFullPicture(true) }
            let view = full ? fullPicture?.film ?? playerView : playerView, screen = view.screen
            view.layoutSubtreeIfNeeded()
            func light() -> Int { middle(of: view)?.reduce(0, +) ?? 0 }
            func isGreen() -> Bool { middle(of: view).map { $0[1] > $0[0] + 60 && $0[1] > $0[2] + 60 } ?? false }
            _ = await until(10) { screen.hasPicture && !screen.isHolding && view.stillImage == nil && light() > 60 && !isGreen() }
            let before = middle(of: view) ?? []
            // Where the window server gives no film, what the screen holds has to do.
            let seen = before.reduce(0, +) > 60
            GreenCompositor.stop()
            player.onItem = { item in
                let slow = item.videoComposition?.mutableCopy() as? AVMutableVideoComposition
                slow?.customVideoCompositorClass = GreenCompositor.self
                item.videoComposition = slow
            }
            if playing { player.play() }
            _ = try await call("timeline.split", ["time": .number(cut)])
            let asked = await until(10) { GreenCompositor.isAsked }
            // The layer is empty by now, or says nothing and shows the old one for longer.
            _ = await until(1) { !screen.hasPicture }
            let held = screen.isHolding
            let during = middle(of: view) ?? [], off = zip(during, before).map { abs($0 - $1) }.max() ?? 255
            let same = !seen || (playing ? during.reduce(0, +) > before.reduce(0, +) / 2 : off < 4)
            GreenCompositor.go()
            // Nothing lies over the new one, which is another color so that this can be seen.
            let next = await until(10) { screen.hasPicture && !screen.isHolding && (!seen || isGreen()) }
            check(name, asked && held && same && next && player.isPlaying == playing,
                  "new item asked \(asked), last picture held \(held), before \(before), then \(during), its own picture after \(next): \(middle(of: view) ?? []), plays \(player.isPlaying)\(seen ? "" : ", the window server shows no film")")
            player.onItem = nil
            if full { fullPicture?.leave() }
            player.pause()
            _ = try await call("history.undo", [:])
            // The window hears of it a moment later, so the film itself is asked.
            _ = await until(10) { await player.revision == self.runtime.editor.session?.revision && self.playerView.screen.hasPicture && !self.playerView.screen.isHolding }
        }
    }
}
