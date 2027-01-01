import AVFoundation
import EditorCore
import EditorKit
@testable import MediaEngine
import Testing

extension PlayerTests {
    @Test func reverseFromTheEndAndSpaceAtNormalSpeed() async throws {
        let r = try await rig()
        let p = r.player
        await p.seek(p.duration)
        p.shuttle(.reverse)
        #expect(p.player.rate == -1 && p.player.isMuted)
        p.shuttle(.reverse)
        #expect(p.player.rate == -2)
        p.togglePlay()
        #expect(!p.isPlaying)
        await p.seek(f(20))
        p.togglePlay()
        #expect(p.player.rate == 1 && !p.player.isMuted)
        p.shuttle(.forward)
        #expect(p.player.rate == 2 && !p.player.isMuted)
        p.shuttle(.forward)
        #expect(p.player.rate == 4 && p.player.isMuted)
        p.shuttle(.stop)
        try await r.editor.closeProject()
    }

    /// Playback composes ahead. The first picture after a loop may still
    /// show its neighbor when the clock catches it and the person stops.
    @Test func pausingJustAfterALoopShowsTheFrameUnderThePlayhead() async throws {
        let r = try await rig()
        try await r.session.apply([AddTrack(kind: .overlay, id: "over"),
                                   AddClip(track: "over", asset: "src", start: .zero, sourceStart: f(100), sourceDuration: f(53), id: "o")])
        await r.player.follow()
        r.player.player.currentItem?.add(r.output)
        for rate: Float in [1, -1, -2] {
            let loop = rate < 0 ? TimeRange(start: f(10), duration: f(12)) : TimeRange(start: f(20), duration: f(8))
            for _ in 0..<6 {
                await r.player.seek(f(35))
                r.player.setLoop(loop)
                r.player.play(rate: rate)
                try await Task.sleep(for: .milliseconds(rate == -2 ? 55 : 65))
                r.player.pause()
                r.player.setLoop(nil)
                try await Task.sleep(for: .milliseconds(70))
                let n = Int(r.player.currentTime.ticks / f(1).ticks)
                // The display timestamp is either the frame start or the
                // fractional time of the pause. Accept only this frame.
                let frame = try await shown(r, at: f(n), duringFrame: true)
                try #require(frame == n)
            }
        }
        try await r.editor.closeProject()
    }
}
