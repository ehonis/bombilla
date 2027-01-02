#if DEBUG
import EditorCore
import EditorKit
@testable import MediaEngine
import Testing

extension PlayerTests {
    @Test func aReplacementRevealsTheStepItLands() async throws {
        let r = try await rig(follow: false)
        try await r.session.apply([SlipClip(id: "b", by: f(1))])
        let next = try await r.media.composition(preview: r.player.previewMode)
        let revision = await r.session.revision
        let n = try #require((1..<53).first { i in
            guard let a = r.player.built?.inOrderStart(at: f(i)), let b = next.inOrderStart(at: f(i)) else { return false }
            return a < f(i) && b < f(i)
        })
        var shown: [Time] = []
        r.player.onNavigate = { shown.append($0) }
        let old = Gate(), releaseOld = Gate(), new = Gate(), releaseNew = Gate()
        r.player.afterLeadIn = { old.signal(); await releaseOld.wait() }
        let step = Task { await r.player.step(frames: n) }
        await old.wait()
        r.player.afterLeadIn = { new.signal(); await releaseNew.wait() }
        let install = Task { await r.player.install(next, from: revision) }
        await new.wait()
        // The old item gives up before its replacement finishes the seek.
        releaseOld.signal()
        await step.value
        #expect(r.player.seeksLanded == 0)
        #expect(shown.isEmpty)
        releaseNew.signal()
        await install.value
        r.player.afterLeadIn = nil
        #expect(r.player.currentTime == f(n))
        #expect(shown == [f(n)])
        try await r.editor.closeProject()
    }

    @Test func aStepDuringReopenRevealsOnce() async throws {
        let r = try await rig(follow: false)
        var shown: [Time] = []
        r.player.onNavigate = { shown.append($0) }
        let empty = Gate(), release = Gate()
        r.player.beforeRebuild = { empty.signal(); await release.wait() }
        let opening = Task { await r.player.reopen() }
        await empty.wait()
        #expect(r.player.built == nil)
        await r.player.step(frames: 10)
        #expect(shown.isEmpty)
        release.signal()
        await opening.value
        r.player.beforeRebuild = nil
        #expect(r.player.currentTime == f(10))
        #expect(shown == [f(10)])
        await r.player.reopen()
        #expect(shown == [f(10)])
        try await r.editor.closeProject()
    }

    enum Interruption: CaseIterable { case cancel, close, play, seek }

    @Test(arguments: Interruption.allCases)
    func interruptedStepsDoNotReveal(_ interruption: Interruption) async throws {
        let r = try await rig(follow: false)
        var shown: [Time] = []
        r.player.onNavigate = { shown.append($0) }
        let held = Gate(), release = Gate()
        let from = try #require(r.player.built?.inOrderStart(at: f(15)))
        try #require(from < f(15))
        r.player.afterLeadIn = { held.signal(); await release.wait() }
        let step = Task { await r.player.step(frames: 15) }
        await held.wait()
        r.player.afterLeadIn = nil
        var replacement: Task<Void, Never>?
        switch interruption {
        case .cancel:
            step.cancel()
            await step.value
            await r.player.reopen()
        case .close:
            // The editor has closed, but follow() has not run yet.
            try await r.editor.closeProject()
        case .play:
            r.player.play()
            r.player.pause()
        case .seek:
            let ready = Gate()
            r.player.readyToSeek = { ready.signal() }
            replacement = Task { await r.player.seek(f(10)) }
            await ready.wait()
        }
        release.signal()
        await step.value
        await replacement?.value
        #expect(shown.isEmpty)
        try await r.editor.closeProject()
    }

    @Test func aStepPastTheEndRevealsTheFinalFrame() async throws {
        let r = try await rig(follow: false)
        await r.player.seek(f(52))
        try await r.session.apply([RemoveClips(ids: ["d"])])
        var shown: [Time] = []
        r.player.onNavigate = { shown.append($0) }
        let editing = Gate(), release = Gate()
        r.player.beforeRebuild = { editing.signal(); await release.wait() }
        let build = Task { await r.player.rebuild() }
        await editing.wait()
        await r.player.step(frames: 2)
        #expect(r.player.currentTime == f(54))
        #expect(shown.isEmpty)
        release.signal()
        await build.value
        #expect(r.player.currentTime == f(38))
        #expect(shown == [f(38)])
        try await r.editor.closeProject()
    }

    @Test func aJumpWithoutAnotherEdgeRevealsThePlayhead() async throws {
        let r = try await rig(follow: false)
        let project = await r.session.project
        var shown: [Time] = []
        r.player.onNavigate = { shown.append($0) }
        await r.player.jump(.previousEdge, in: project)
        await r.player.seek(f(53))
        await r.player.jump(.nextEdge, in: project)
        await r.player.jump(.nextEdge, in: project, reveal: false)
        #expect(shown == [.zero, f(53)])
        try await r.editor.closeProject()
    }
}
#endif
