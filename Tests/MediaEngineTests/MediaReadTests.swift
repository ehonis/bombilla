import AVFoundation
import EditorCore
import EditorKit
import Foundation
import MediaEngine
import Testing

struct MediaReadTests {
    @MainActor @Test func timedToolsAnswerWhileTwentySoundsLoad() async throws {
        let b = try await LayerTests.Bench()
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let samples = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24_000)!
        samples.frameLength = samples.frameCapacity
        samples.floatChannelData![0].initialize(repeating: 0.2, count: 24_000)
        let paths = try (0..<20).map { i -> JSONValue in
            let url = b.dir.appendingPathComponent("sound-\(i).wav")
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: samples)
            return .string(url.path)
        }
        try await b.call("media.import", ["paths": .array(paths)])
        let media = try await b.project.media
        #expect(media.count == 20)
        // The timeline asks for all of them at once. Include time spent
        // waiting for a worker to resume the caller in the measurement.
        try await withThrowingTaskGroup(of: Int.self) { group in
            for a in media {
                group.addTask { try await AnalysisTools.levels.envelope(for: a).rmsDB.count }
            }
            let start = ContinuousClock.now
            try await Task.sleep(for: .milliseconds(10))
            let answer = try await b.call("media.list")
            #expect(start.duration(to: .now) < .seconds(1))
            #expect(answer["media"]?.arrayValue?.count == 20)
            for try await frames in group { #expect(frames == 50) }
        }
        let track = try await b.call("track.add", ["kind": .string("audio"), "name": .string("Sound")])
        let id = try #require(track["applied"]?.arrayValue?.first?["args"]?["id"])
        try await b.call("clip.add", ["asset": .string(media[0].id.raw), "track": id, "start": .number(0)])
        try await withThrowingTaskGroup(of: JSONValue.self) { group in
            for a in media {
                group.addTask { try await b.call("audio.loudness", ["asset": .string(a.id.raw)]) }
                group.addTask { try await b.call("audio.normalize", ["track": id, "dryRun": .bool(true)]) }
            }
            let start = ContinuousClock.now
            try await Task.sleep(for: .milliseconds(10))
            _ = try await b.call("app.info")
            #expect(start.duration(to: .now) < .seconds(1))
            var count = 0
            for try await result in group {
                #expect((result["measured"] ?? result)["seconds"]?.doubleValue == 0.5)
                count += 1
            }
            #expect(count == 40)
        }
        await b.clean()
    }
}
