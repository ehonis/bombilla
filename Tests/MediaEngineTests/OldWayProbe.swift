import AVFoundation
import EditorCore
import Foundation
@testable import MediaEngine
import Testing

/// Temporary, for one CI run: what the scaled segments used before do on this macOS.
@Suite(.serialized) struct OldWayProbe {
    @Test func oldWay() async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let src = try await film.source(8), asset = AVURLAsset(url: URL(fileURLWithPath: src.path), options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let track = try await asset.loadTracks(withMediaType: .audio)[0]
        var rows = ["macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"]
        for speed in [2, 1.22, 1.1, 0.5] {
            let p = film.project(src, [(2.5, 0.5, 1), (1, 0.5, 1), (3.1, 0.5, speed), (2.0, 0.5, 1)])
            var failed = 0, seen: [String: Int] = [:]
            for _ in 0..<10 {
                let comp = AVMutableComposition(), t = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: 1)!
                let q = AVMutableAudioMixInputParameters(track: t), mix = AVMutableAudioMix()
                q.audioTimePitchAlgorithm = .spectral
                for c in p.tracks[1].clips {
                    try t.insertTimeRange(CMTimeRange(start: cm(c.sourceStart), duration: cm(c.sourceDuration)), of: track, at: cm(c.start))
                    if c.sourceDuration != c.duration { t.scaleTimeRange(CMTimeRange(start: cm(c.start), duration: cm(c.sourceDuration)), toDuration: cm(c.duration)) }
                    q.setVolume(1, at: cm(c.start))
                }
                mix.inputParameters = [q]
                var first: [Float]?, ok = true
                for _ in 0..<15 {
                    let a = try await ClickFilm.read(comp, mix)
                    if !ClickFilm.outOfStep(p.tracks[1], a).isEmpty || first.map({ $0 != a }) == true { ok = false }
                    first = first ?? a
                    seen["\(p.tracks[1].clips.flatMap { ClickFilm.lags($0, a).map { $0 ?? 99_999 } })", default: 0] += 1
                }
                if !ok { failed += 1 }
            }
            rows.append("\(speed)x: the test fails in \(failed) of 10 runs; lags of 150 reads \(seen.sorted { $0.value > $1.value }.prefix(6).map { "\($0.value) times \($0.key)" })")
        }
        Issue.record("OLDWAY \(rows.joined(separator: " || "))")
    }
}
