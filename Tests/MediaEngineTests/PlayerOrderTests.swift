#if DEBUG
import EditorCore
import EditorKit
import Foundation
@testable import MediaEngine
import Testing

extension PlayerTests {
    /// The first tool is still in follow(), but its revision is installed.
    /// The second tool can go straight to the player.
    @MainActor final class Gate {
        private var open = false
        private var waiting: CheckedContinuation<Void, Never>?

        func wait() async {
            if !open { await withCheckedContinuation { waiting = $0 } }
        }

        func signal() {
            open = true
            waiting?.resume()
            waiting = nil
        }
    }

    enum Move: Sendable {
        case seek(Int), step, next, directStep

        @MainActor func run(_ r: Rig) async throws -> Time {
            let name: String, args: JSONValue
            switch self {
            case .seek(let n): (name, args) = ("player.seek", .object(["time": .number(Double(n) / 30)]))
            case .step: (name, args) = ("player.step", .object(["frames": .number(1)]))
            case .next: (name, args) = ("player.jump", .object(["to": .string("nextEdge")]))
            case .directStep:
                await r.player.step(frames: 1)
                return r.player.currentTime
            }
            let tool = try #require(MediaTools.playerTools(r.player).first { $0.name == name })
            let state = try await tool.call(r.editor, arguments: args)
            return Time(seconds: try #require(state["time"]?.doubleValue))
        }
    }

    private func holdRebuild(_ r: Rig, _ move: Move, until release: Gate,
                             onReturn: @escaping @MainActor () -> Void = {}) async throws -> Task<Time, Error> {
        try await r.session.apply([SlipClip(id: "d", by: f(3))])
        let entered = Gate()
        r.player.afterRebuild = {
            entered.signal()
            await release.wait()
        }
        let first = Task {
            let time = try await move.run(r)
            onReturn()
            return time
        }
        await entered.wait()
        r.player.afterRebuild = nil
        return first
    }

    @Test(arguments: [
        (Move.seek(20), Move.seek(10), 10),
        (.step, .step, 2),
        (.seek(20), .step, 21),
        (.step, .seek(10), 10),
        (.next, .next, 30),
        (.seek(20), .directStep, 21),
    ])
    func movesDuringRebuild(first: Move, second: Move, frame: Int) async throws {
        let r = try await rig(follow: false)
        let release = Gate(), ready = Gate()
        let older = try await holdRebuild(r, first, until: release)
        r.player.readyToSeek = { ready.signal() }
        let newer = Task { try await second.run(r) }
        await ready.wait()
        release.signal()
        let a = try await older.value, b = try await newer.value
        #expect(a == f(frame))
        #expect(b == f(frame))
        #expect(r.player.currentTime == f(frame))
        try await r.editor.closeProject()
    }

    /// A time clicked in one project, whose turn comes when another is open, moves nothing there.
    @Test func aSeekForOneProjectLeavesAnother() async throws {
        let r = try await rig(follow: false), copy = r.session.url.deletingLastPathComponent().appendingPathComponent("copy.bombilla")
        try FileManager.default.copyItem(at: r.session.url, to: copy)
        var mine = EditContext(author: .person)
        mine.session = r.session
        try await EditContext.$current.withValue(mine) { _ = try await Move.seek(5).run(r) }
        #expect(r.player.currentTime == f(5))
        _ = try await r.editor.openProject(at: copy.path)
        #expect(try await Move.seek(20).run(r) == f(20))
        await EditContext.$current.withValue(mine) {
            let error = await #expect(throws: EditorError.self) { try await Move.seek(10).run(r) }
            #expect(error == .otherProject)
        }
        #expect(r.player.currentTime == f(20))
        try await r.editor.closeProject()
        _ = try await Move.seek(10).run(r)
    }

    /// What a drag showed in one project is not in the picture of the next, even a copy with the same looks.
    @Test func aLivePreviewStaysInItsProject() async throws {
        let r = try await rig(follow: false)
        try await r.session.apply([CreateLook(name: "look", id: "look"), AssignLook(look: "look", clips: ["a"])])
        await r.player.follow()
        let stored = try #require(r.player.built?.live.current("look"))
        let copy = r.session.url.deletingLastPathComponent().appendingPathComponent("copy.bombilla")
        try FileManager.default.copyItem(at: r.session.url, to: copy)
        var dragged = await r.session.project
        dragged.looks[0].exposure = 50
        r.player.previewLive(dragged)
        #expect(r.player.built?.live.current("look") != stored)
        _ = try await r.editor.openProject(at: copy.path)
        await r.player.follow()
        #expect(r.player.built?.live.current("look") == stored)
        try await r.editor.closeProject()
    }

    @Test(arguments: [false, true]) func aReadySeekPassesAnOlderRebuild(step: Bool) async throws {
        let r = try await rig(follow: false)
        let release = Gate(), ready = Gate(), resumed = Gate()
        defer { release.signal() }
        let older = try await holdRebuild(r, step ? .step : .seek(20), until: release) {
            #expect(r.player.seeksLanded == 1)
        }
        if step {
            r.player.play()
            #expect(r.player.isPlaying)
        }
        r.player.readyToSeek = { ready.signal() }
        let newer = Task { try await Move.seek(10).run(r) }
        await ready.wait()
        // Ready is said before the seek is applied. It lands while the rebuild is still held.
        let last = try await newer.value
        #expect(!r.player.isPlaying)
        try #require(r.player.currentTime == f(10))
        #expect(r.player.seeksLanded == 1)
        let first = try await older.value
        #expect(first == f(10) && last == f(10))
        r.player.readyToSeek = { resumed.signal() }
        release.signal()
        await resumed.wait()
        #expect(r.player.currentTime == f(10))
        try await r.editor.closeProject()
    }

    @Test func onlyThePersonsNavigationRevealsItsTarget() async throws {
        let r = try await rig()
        var shown: [Time] = []
        r.player.onNavigate = { shown.append($0) }
        _ = try await Move.step.run(r)
        #expect(shown == [f(1)])
        _ = try await Move.next.run(r)
        #expect(shown == [f(1), f(15)])
        let agent = EditContext(author: Author(kind: .agent, id: "navigation"))
        try await EditContext.$current.withValue(agent) {
            _ = try await Move.step.run(r)
            _ = try await Move.next.run(r)
        }
        #expect(r.player.currentTime == f(30))
        #expect(shown == [f(1), f(15)])
        await r.player.step(frames: -1)
        #expect(shown == [f(1), f(15), f(29)])
        let project = await r.session.project
        r.player.play()
        await r.player.jump(.start, in: project)
        r.player.pause()
        #expect(shown == [f(1), f(15), f(29)])
        try await r.editor.closeProject()
    }

    @Test(arguments: [Move.step, .next]) func replacedNavigationDoesNotRevealAnAgentsSeek(_ move: Move) async throws {
        let r = try await rig(follow: false)
        var shown: [Time] = []
        r.player.onNavigate = { shown.append($0) }
        let release = Gate()
        let first = try await holdRebuild(r, move, until: release)
        let agent = EditContext(author: Author(kind: .agent, id: "navigation"))
        let time = try await EditContext.$current.withValue(agent) { try await Move.seek(10).run(r) }
        release.signal()
        _ = try await first.value
        #expect(time == f(10))
        #expect(shown.isEmpty)
        try await r.editor.closeProject()
    }

    @Test(arguments: [false, true]) func discardedNavigationDoesNotReveal(close: Bool) async throws {
        let r = try await rig(follow: false)
        var shown: [Time] = []
        r.player.onNavigate = { shown.append($0) }
        let release = Gate()
        let first = try await holdRebuild(r, .step, until: release)
        if close {
            try await r.editor.closeProject()
            await r.player.follow()
        } else {
            first.cancel()
        }
        _ = try await first.value
        release.signal()
        #expect(shown.isEmpty)
        if !close { try await r.editor.closeProject() }
    }

    /// For a moment after it is told something AVPlayer on macOS 26 gives the
    /// rate from before. New sound put into the player just then must neither
    /// start a paused film nor stop one that plays.
    @Test(arguments: [false, true]) func anOldRateDoesNotCount(_ plays: Bool) async throws {
        let r = try await rig()
        await r.player.seek(f(5))
        await r.media.invalidate()
        let next = try await r.media.composition(preview: r.player.previewMode), revision = await r.session.revision
        r.player.play()
        if !plays { r.player.pause() }
        r.player.player.rate = plays ? 0 : 1
        #expect(r.player.isPlaying == plays)
        await r.player.install(next, from: revision)
        #expect(r.player.isPlaying == plays)
        if plays { #expect(r.player.player.rate == 1) }
        r.player.pause()
        try await r.editor.closeProject()
    }

    @Test func stepsCountOnlyFromTheSeekTheyFollow() async throws {
        let r = try await rig(follow: false)
        let release = Gate(), ready = Gate(), next = Gate()
        defer { release.signal() }
        let first = try await holdRebuild(r, .seek(20), until: release)
        r.player.readyToSeek = { ready.signal() }
        let step = Task { try await Move.step.run(r) }
        await ready.wait()
        r.player.readyToSeek = { next.signal() }
        let second = Task { try await Move.seek(10).run(r) }
        await next.wait()
        let sought = try await second.value
        #expect(sought == f(10))
        try #require(r.player.currentTime == f(10))
        let last = try await Move.step.run(r)
        #expect(last == f(11))
        release.signal()
        _ = try await (first.value, step.value)
        #expect(r.player.currentTime == f(11))
        try await r.editor.closeProject()
    }

    @Test func aQueuedSeekClampsToTheNewerBuild() async throws {
        let r = try await rig(follow: false)
        let release = Gate(), ready = Gate(), resumeSeek = Gate()
        let first = try await holdRebuild(r, .seek(20), until: release)
        r.player.beforeSeek = { ready.signal(); await resumeSeek.wait() }
        let pastEnd = Task { try await Move.seek(90).run(r) }
        await ready.wait()
        r.player.beforeSeek = nil
        // The second seek was prepared against the previous revision.
        try await r.session.undo()
        await r.player.rebuild()
        resumeSeek.signal()
        let landed = try await pastEnd.value
        release.signal()
        _ = try await first.value
        #expect(landed == f(53))
        #expect(r.player.currentTime == f(53))
        await r.player.step(frames: -1)
        #expect(r.player.currentTime == f(52))
        try await r.editor.closeProject()
    }

    @Test func cancelledScrubDoesNotHoldTheNextSeek() async throws {
        let r = try await rig(follow: false)
        await r.player.seek(f(5))
        let release = Gate()
        let scrub = try await holdRebuild(r, .seek(20), until: release)
        scrub.cancel()
        let last = try await Move.seek(10).run(r)
        #expect(last == f(10))
        release.signal()
        _ = try await scrub.value
        #expect(r.player.currentTime == f(10))
        try await r.editor.closeProject()
    }

    @Test func aCancelledTargetDoesNotCountForAStep() async throws {
        let r = try await rig(follow: false)
        let release = Gate(), ready = Gate()
        let first = try await holdRebuild(r, .seek(20), until: release)
        let resumeScrub = Gate()
        r.player.beforeSeek = { ready.signal(); await resumeScrub.wait() }
        let scrub = Task { await r.player.seek(f(5)) }
        await ready.wait()
        r.player.beforeSeek = nil
        scrub.cancel()
        await scrub.value
        resumeScrub.signal()
        let step = Task.immediate { @MainActor in await r.player.step(frames: 1) }
        release.signal()
        _ = try await first.value
        await step.value
        #expect(r.player.currentTime == f(21))
        try await r.editor.closeProject()
    }

    @Test func aReadyStepCannotOutliveItsProject() async throws {
        let r = try await rig(follow: false)
        let release = Gate(), ready = Gate()
        let first = try await holdRebuild(r, .seek(20), until: release)
        r.player.readyToSeek = { ready.signal() }
        let next = Task { await r.player.step(frames: 1) }
        await ready.wait()
        try await r.editor.closeProject()
        // The player has not yet been told to follow the replacement session.
        _ = try await r.editor.openProject(at: r.session.url.path)
        release.signal()
        _ = try await first.value
        await next.value
        #expect(r.player.currentTime == .zero)
        try await r.editor.closeProject()
    }

    @Test(arguments: [false, true]) func closingDuringRebuildDropsTheOldSeek(reopen: Bool) async throws {
        let r = try await rig(follow: false)
        let release = Gate()
        let old = try await holdRebuild(r, .seek(20), until: release)
        try await r.editor.closeProject()
        await r.player.follow()
        if reopen { _ = try await r.editor.openProject(at: r.session.url.path) }
        release.signal()
        _ = try await old.value
        if reopen { await r.player.follow() }
        #expect(r.player.currentTime == .zero)
        try await r.editor.closeProject()
    }
}
#endif
