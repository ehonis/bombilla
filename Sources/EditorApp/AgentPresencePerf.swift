import AppKit
import EditorCore
import EditorKit
import MediaEngine

#if DEBUG
/// `ui.agentPerfTest`: how smooth the window stays while an agent works on a
/// long timeline. It builds a scratch project of many cuts, then lets an
/// agent make quick changes twice, once with the agent's playhead and rings
/// and once without, and times every frame the screen asked for meanwhile.
extension MainWindowController {
    func agentPerfTool() -> Tool {
        let w = AppBox(value: self)
        return Tool("ui.agentPerfTest", .manage, "Measure how smooth the window is while an agent makes quick changes on a long timeline: builds a scratch project of many cuts from the given video, then makes the changes as an agent twice, with the agent's playhead shown and without, and reports the time between frames (median, 95th percentile, worst, frames over 16.7 ms and over 25 ms) and how long the agent's marks took to draw. The open project is closed first and opened again at the end.", [
            Parameter("media", .string, "A video file to build the scratch project from", required: true),
            Parameter("cuts", .integer, "Clips on the main track; default 500"),
            Parameter("changes", .integer, "Changes the agent makes each time; default 50"),
            Parameter("every", .number, "Seconds between two changes; default 0.06"),
        ]) { _, args in
            let path = (try args.requiredString("media") as NSString).expandingTildeInPath
            let cuts = try args.int("cuts") ?? 500, changes = try args.int("changes") ?? 50, every = try args.double("every") ?? 0.06
            return await EditContext.$current.withValue(EditContext(author: .person)) { await w.value.agentPerfTest(media: path, cuts: cuts, changes: changes, every: every) }
        }
    }

    private func agentPerfCall(_ name: String, _ args: [String: JSONValue]) async throws -> JSONValue {
        guard let tool = runtime.tool(name) else { throw EditorError(.notFound, "no tool \(name)") }
        return try await tool.call(runtime.editor, arguments: .object(args))
    }

    func agentPerfTest(media path: String, cuts: Int, changes: Int, every: Double) async -> JSONValue {
        var out: [String: JSONValue] = [:]
        let previous = await runtime.editor.session?.url
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-agentperf-\(UUID().uuidString).bombilla")
        do {
            if previous != nil { _ = try await agentPerfCall("project.close", [:]) }
            let probe = try await AVMediaProber().probe(URL(fileURLWithPath: path))
            _ = try await agentPerfCall("project.create", ["path": .string(dir.path), "name": .string("agent perf test"), "frameRate": .number(60),
                                                           "width": .number(Double(probe.video?.width ?? 1080)), "height": .number(Double(probe.video?.height ?? 1920))])
            let imported = try await agentPerfCall("media.import", ["paths": .array([.string(path)])])
            guard let asset = imported["added"]?.arrayValue?.first?["id"]?.stringValue,
                  let main = await runtime.editor.session?.project.tracks.first?.id else { throw EditorError.invalid("the video did not import") }
            var start = 0.0, commands: [JSONValue] = []
            for i in 0..<cuts {
                let len = 0.5 + Double(i % 11) / 10
                let src = (Double(i) * 1.37).truncatingRemainder(dividingBy: max(0.1, probe.duration.seconds - len))
                commands.append(.object(["name": .string("clip.add"), "args": .object([
                    "asset": .string(asset), "track": .string(main.raw), "start": .number(start), "sourceStart": .number(src), "sourceDuration": .number(len)])]))
                start += len
            }
            _ = try await agentPerfCall("batch.apply", ["commands": .array(commands)])
            let end = Date().addingTimeInterval(10)
            while project?.tracks.first?.clips.count != cuts, Date() < end { try? await Task.sleep(nanoseconds: 50_000_000) }
            try? await Task.sleep(nanoseconds: 1_500_000_000)   // waveforms load
            out["cuts"] = .number(Double(cuts))
            // A working zoom, with a few hundred cuts in view.
            timeline.pixelsPerSecond = 60
            for (name, shown) in [("withAgentPlayhead", true), ("withoutAgentPlayhead", false)] {
                presence.hiddenForTest = !shown
                out[name] = try await agentRun(changes: changes, every: every, on: main)
                presence.finish()
                try? await Task.sleep(nanoseconds: 800_000_000)
            }
            presence.hiddenForTest = false
            _ = try await agentPerfCall("project.close", [:])
            try? FileManager.default.trashItem(at: dir, resultingItemURL: nil)
        } catch {
            out["error"] = .string("\(error)")
            presence.hiddenForTest = false
            _ = try? await agentPerfCall("project.close", [:])
            try? FileManager.default.trashItem(at: dir, resultingItemURL: nil)
        }
        if let previous { _ = try? await agentPerfCall("project.open", ["path": .string(previous.path)]) }
        return .object(out)
    }

    /// Quick changes as an agent, all over the part in view: a change of sound,
    /// and every fifth a trim that moves everything after it.
    private func agentRun(changes: Int, every: Double, on main: EntityID) async throws -> JSONValue {
        let agent = EditContext(author: Author(kind: .agent, name: "perf", id: "agent-perf"))
        let clock = FrameClock()
        presence.view.drawMs = []
        clock.start(on: timeline)
        let clips = project?.tracks.first?.clips ?? []
        let seen = clips.filter { timeline.visibleTimes.start <= $0.start && $0.end <= timeline.visibleTimes.end }
        let pool = seen.count > 10 ? seen : clips
        try await EditContext.$current.withValue(agent) {
            _ = try await agentPerfCall("edit.begin", ["title": .string("Quick changes")])
            for i in 0..<changes {
                let c = pool[(i * 7) % pool.count]
                if i % 5 == 4 {
                    _ = try await agentPerfCall("clip.trim", ["id": .string(c.id.raw), "edge": .string("end"), "by": .number(-0.02), "mode": .string("ripple")])
                } else {
                    _ = try await agentPerfCall("clip.setAudio", ["ids": .array([.string(c.id.raw)]), "gainDB": .number(-Double(i % 12))])
                }
                try? await Task.sleep(nanoseconds: UInt64(every * 1_000_000_000))
            }
        }
        // The last rings let go.
        try? await Task.sleep(nanoseconds: 1_300_000_000)
        clock.stop()
        let gaps = zip(clock.stamps.dropFirst(), clock.stamps).map { ($0 - $1) * 1000 }.sorted()
        func at(_ q: Double) -> Double { gaps.isEmpty ? 0 : gaps[min(gaps.count - 1, Int(Double(gaps.count - 1) * q))] }
        let round = { (v: Double) in JSONValue.number((v * 100).rounded() / 100) }
        let draws = presence.view.drawMs.sorted()
        return .object([
            "frames": .number(Double(gaps.count)), "medianMs": round(at(0.5)), "p95Ms": round(at(0.95)), "worstMs": round(gaps.last ?? 0),
            "over16ms": .number(Double(gaps.filter { $0 > 16.7 * 1.2 }.count)), "over25ms": .number(Double(gaps.filter { $0 > 25 }.count)),
            "agentMarksDrawn": .number(Double(draws.count)), "agentMarksMedianMs": round(draws.isEmpty ? 0 : draws[draws.count / 2]), "agentMarksWorstMs": round(draws.last ?? 0),
        ])
    }
}

/// The time of every frame the screen asks for.
@MainActor
private final class FrameClock: NSObject {
    private(set) var stamps: [CFTimeInterval] = []
    private var link: CADisplayLink?

    func start(on view: NSView) {
        stamps = []
        let l = view.displayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ l: CADisplayLink) { stamps.append(CACurrentMediaTime()) }
}
#endif
