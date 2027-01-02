#if DEBUG
import AppKit
import AVFoundation
import EditorCore
import EditorKit
import Foundation
@testable import MediaEngine
import Testing

/// Draws nothing until it is let: a new item that has no picture yet, for as long as a test wants.
private final class SlowCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    nonisolated(unsafe) private static var waiting: [() -> Void]?
    private static let lock = NSLock()
    private let real = LayerCompositor()
    var sourcePixelBufferAttributes: [String: any Sendable]? { real.sourcePixelBufferAttributes }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] { real.requiredPixelBufferAttributesForRenderContext }
    var supportsHDRSourceFrames: Bool { true }
    var supportsWideColorSourceFrames: Bool { true }
    var canConformColorOfSourceFrames: Bool { true }
    func renderContextChanged(_ c: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        let held = Self.lock.withLock { () -> Bool in
            guard Self.waiting != nil else { return false }
            Self.waiting?.append { self.real.startRequest(request) }
            return true
        }
        if !held { real.startRequest(request) }
    }

    /// Whether the new item wants its first picture.
    static var isAsked: Bool { lock.withLock { waiting?.isEmpty == false } }
    static func stop() { lock.withLock { waiting = waiting ?? [] } }
    static func go() {
        let all = lock.withLock { defer { waiting = nil }; return waiting ?? [] }
        for f in all { f() }
    }
}

/// The windows of the tests that run.
@MainActor private final class Windows {
    private var all: [NSWindow] = []
    func keep(_ w: NSWindow) { all.append(w) }
    func close() { all.forEach { $0.close() }; all = [] }
}
@MainActor private let windows = Windows()

extension PlayerTests {
    /// Waits for what has to come; the limit is only there so a failure ends.
    private func until(_ ok: () -> Bool) async -> Bool {
        for _ in 0..<1000 where !ok() {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return ok()
    }

    /// A film on a screen, and an edit whose item has no picture until `SlowCompositor.go`.
    private func swapping(playing: Bool = false, _ edit: ((Rig) async throws -> Void)? = nil) async throws -> (Rig, FilmScreen, Task<Void, Never>) {
        let r = try await rig(follow: false), screen = FilmScreen(background: CGColor(gray: 0, alpha: 1))
        // A layer has a picture to give only in a window. This one is beside every display.
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 320, height: 240), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = NSView()
        view.wantsLayer = true
        view.layer?.addSublayer(screen.layer)
        window.contentView = view
        window.orderBack(nil)
        windows.keep(window)
        screen.frame = view.bounds
        screen.player = r.player
        await r.player.follow()
        await r.player.seek(f(10))
        // A frame that came late is drawn again, and that would put the real compositor back.
        #expect(try await shown(r, at: f(10)) == Self.expected(10))
        try #require(await until { screen.hasPicture })
        if playing { r.player.play() }
        SlowCompositor.stop()
        r.player.onItem = { item in
            let slow = item.videoComposition?.mutableCopy() as? AVMutableVideoComposition
            slow?.customVideoCompositorClass = SlowCompositor.self
            item.videoComposition = slow
        }
        if let edit { try await edit(r) } else { try await r.session.apply([SplitAt(time: f(40))]) }
        return (r, screen, await following(r))
    }

    /// The player follows the edit by itself. A rebuild asked for here as well would find the film
    /// built and draw it again, with the real compositor.
    private func following(_ r: Rig) async -> Task<Void, Never> {
        let revision = await r.session.revision
        return Task { #expect(await until { r.player.revision == revision || r.player.revision == -1 }, "or closed") }
    }

    private func finish(_ r: Rig) async throws {
        SlowCompositor.go()
        r.player.pause()
        windows.close()
        try await r.editor.closeProject()
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func theLastPictureStaysUntilTheNext(playing: Bool) async throws {
        let (r, screen, swap) = try await swapping(playing: playing)
        #expect(await until { SlowCompositor.isAsked }, "the new item wants one")
        #expect(screen.isHolding)
        SlowCompositor.go()
        #expect(await until { screen.hasPicture })
        #expect(await until { !screen.isHolding }, "the new one is there")
        await swap.value
        #expect(r.player.isPlaying == playing)
        try await finish(r)
    }

    /// Two edits close together: the picture from before both stays until the second has its own.
    @Test(.timeLimit(.minutes(1))) func twoSwapsInARowKeepThePicture() async throws {
        let (r, screen, swap) = try await swapping()
        #expect(await until { SlowCompositor.isAsked })
        try await r.session.apply([SplitAt(time: f(41))])
        let next = await following(r)
        #expect(screen.isHolding)
        SlowCompositor.go()
        await swap.value
        await next.value
        #expect(await until { screen.hasPicture && !screen.isHolding })
        try await finish(r)
    }

    /// The playhead goes where it was asked to, and what was held is gone by then.
    @Test(.timeLimit(.minutes(1))) func aJumpDuringTheSwapEndsOnItsOwnPicture() async throws {
        let (r, screen, swap) = try await swapping()
        #expect(await until { SlowCompositor.isAsked })
        let jump = Task { await r.player.seek(f(20)) }
        SlowCompositor.go()
        await swap.value
        await jump.value
        #expect(r.player.currentTime == f(20))
        #expect(await until { screen.hasPicture && !screen.isHolding })
        try await finish(r)
    }

    enum Leaving: CaseIterable { case close, other, reopen, leave }

    /// A picture of a film that is gone stays nowhere, however long the next one takes.
    @Test(.timeLimit(.minutes(1)), arguments: Leaving.allCases) func aHeldPictureStaysInItsFilm(_ how: Leaving) async throws {
        let (r, screen, swap) = try await swapping()
        #expect(await until { SlowCompositor.isAsked })
        try #require(screen.isHolding)
        var after: Task<Void, Never>?
        switch how {
        case .close:
            try await r.editor.closeProject()
            await r.player.follow()
        case .other:
            let copy = r.session.url.deletingLastPathComponent().appendingPathComponent("copy.bombilla")
            try FileManager.default.copyItem(at: r.session.url, to: copy)
            _ = try await r.editor.openProject(at: copy.path)
            after = Task { await r.player.follow() }
        case .reopen: after = Task { await r.player.reopen() }
        case .leave: screen.player = nil
        }
        #expect(await until { !screen.isHolding }, "before the next one has a picture")
        SlowCompositor.go()
        await swap.value
        await after?.value
        #expect(!screen.isHolding)
        try await finish(r)
    }

    /// Another film's first picture is never covered by the last one of this.
    @Test(.timeLimit(.minutes(1))) func anotherFilmTakesNoPictureAlong() async throws {
        let (r, screen, swap) = try await swapping()
        SlowCompositor.go()
        await swap.value
        try #require(await until { screen.hasPicture && !screen.isHolding })
        let copy = r.session.url.deletingLastPathComponent().appendingPathComponent("copy.bombilla")
        try FileManager.default.copyItem(at: r.session.url, to: copy)
        SlowCompositor.stop()
        _ = try await r.editor.openProject(at: copy.path)
        let follow = Task { await r.player.follow() }
        #expect(await until { SlowCompositor.isAsked })
        #expect(!screen.isHolding)
        SlowCompositor.go()
        await follow.value
        try await finish(r)
    }

    /// With nothing left there is no next picture to wait for, so none is held.
    @Test(.timeLimit(.minutes(1))) func anEmptiedFilmShowsNothing() async throws {
        let (r, screen, swap) = try await swapping { r in
            let ids = await r.session.project.tracks.flatMap { $0.clips.map(\.id) }
            try await r.session.apply([RemoveClips(ids: ids)])
        }
        await swap.value
        #expect(!screen.isHolding)
        try await finish(r)
    }
}
#endif
