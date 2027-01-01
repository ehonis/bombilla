import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// `ui.perfTest`: how smooth the window is on a long timeline. It builds a
/// scratch project of many cuts from one video and times, on the main
/// thread, every redraw while the timeline scrolls, zooms, drags and trims
/// a clip and scrubs, plus how closely the player's picture follows a
/// scrub done at a person's speed. A frame at 60 Hz has 16.7 ms.
extension MainWindowController {
    func perfTool() -> Tool {
        let w = AppBox(value: self)
        return Tool("ui.perfTest", .manage, "Measure how smooth the window is on a long timeline: builds a scratch project of many cuts from the given video, then times every redraw while the timeline scrolls, zooms, drags and trims a clip, holds a file over it, goes over the cuts with the blade and scrubs, and how closely the player follows a scrub at a person's speed, zoomed in and zoomed out (seeks landed, pictures the compositor made, draw time per event, how late the main thread came back). Reports milliseconds per frame (median, 95th percentile, worst) and frames over the 60 Hz budget. Debug builds also time 50 agent edits twice, with and without live marks. The open project is closed first and opened again at the end.", [
            Parameter("media", .string, "A video file to build the scratch project from", required: true),
            Parameter("cuts", .integer, "Clips on the main track; default 500"),
        ]) { _, args in
            let path = (try args.requiredString("media") as NSString).expandingTildeInPath
            let cuts = try args.int("cuts") ?? 500
            guard (2...5000).contains(cuts) else { throw EditorError.invalid("cuts must be 2 to 5000", parameter: "cuts") }
            let probe = try await AVMediaProber().probe(URL(fileURLWithPath: path))
            let longest = 0.5 + Double(min(cuts - 1, 10)) / 10
            guard probe.video != nil, probe.duration.seconds >= longest else { throw EditorError.invalid("give a video at least \(longest) seconds long", parameter: "media") }
            return await EditContext.$current.withValue(EditContext(author: .person)) { await w.value.perfTest(media: path, cuts: cuts, probe: probe) }
        }
    }

    private func perfCall(_ name: String, _ args: [String: JSONValue]) async throws -> JSONValue {
        guard let tool = runtime.tool(name) else { throw EditorError(.notFound, "no tool \(name)") }
        return try await tool.call(runtime.editor, arguments: .object(args))
    }

    /// Milliseconds of each call, with the view drawn at once.
    private func timed(_ steps: Int, _ body: (Int) -> Void) -> [Double] {
        (0..<steps).map { i in
            let t0 = CACurrentMediaTime()
            body(i)
            timeline.displayIfNeeded(); planStrip.displayIfNeeded()
            return (CACurrentMediaTime() - t0) * 1000
        }
    }

    private static func summary(_ ms: [Double]) -> JSONValue {
        let s = ms.sorted()
        func at(_ q: Double) -> Double { s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count - 1) * q))] }
        let round = { (v: Double) in JSONValue.number((v * 100).rounded() / 100) }
        return .object(["frames": .number(Double(s.count)), "medianMs": round(at(0.5)), "p95Ms": round(at(0.95)),
                        "worstMs": round(s.last ?? 0), "over16ms": .number(Double(s.filter { $0 > 16.7 }.count))])
    }

    private func perfEvent(_ type: NSEvent.EventType, _ p: NSPoint, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: timeline.convert(p, to: nil), modifierFlags: flags,
                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0,
                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    func perfTest(media path: String, cuts: Int, probe: MediaInfo) async -> JSONValue {
        var out: [String: JSONValue] = [:]
        let previous = await runtime.editor.session?.url
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-perf-\(UUID().uuidString).bombilla")
        do {
            if previous != nil { _ = try await perfCall("project.close", [:]) }
            let v = probe.video
            _ = try await perfCall("project.create", ["path": .string(dir.path), "name": .string("ui perf test"),
                                                      "width": .number(Double(v?.width ?? 1080)), "height": .number(Double(v?.height ?? 1920)),
                                                      "frameRate": .number(60)])
            let imported = try await perfCall("media.import", ["paths": .array([.string(path)])])
            guard let asset = imported["added"]?.arrayValue?.first?["id"]?.stringValue else { throw EditorError.invalid("the video did not import") }
            guard let p0 = await runtime.editor.session?.project, let main = p0.tracks.first?.id else { throw EditorError.invalid("no project") }
            // Cuts of 0.5 to 1.5 s, read from all over the file, as after a gap cut.
            let length = probe.duration.seconds
            var start = 0.0
            var commands: [JSONValue] = []
            for i in 0..<cuts {
                let len = 0.5 + Double(i % 11) / 10
                let src = (Double(i) * 1.37).truncatingRemainder(dividingBy: max(0.1, length - len))
                commands.append(.object(["name": .string("clip.add"), "args": .object([
                    "asset": .string(asset), "track": .string(main.raw), "start": .number(start),
                    "sourceStart": .number(src), "sourceDuration": .number(len)])]))
                start += len
            }
            _ = try await perfCall("batch.apply", ["commands": .array(commands)])
            // A card of the plan for every fifth cut, and a comment.
            let made = await runtime.editor.session?.project.tracks.first?.clips ?? []
            _ = try await perfCall("batch.apply", ["commands": .array(stride(from: 0, to: made.count, by: 5).flatMap { i in [
                .object(["name": .string("plan.add"), "args": .object(["what": .string("Shot \(i)"), "id": .string("card\(i)"), "length": .number(4)])]),
                .object(["name": .string("plan.attach"), "args": .object(["card": .string("card\(i)"), "clips": .array([.string(made[i].id.raw)])])]),
                .object(["name": .string("comment.add"), "args": .object(["text": .string("look"), "time": .number(made[i].start.seconds)])]),
            ] })])
            let ok = await waitFor { self.project?.tracks.first?.clips.count == cuts }
            guard ok else { throw EditorError.invalid("the window did not show the \(cuts) cuts") }
            out["cuts"] = .number(Double(cuts))
            out["timelineSeconds"] = .number((start * 10).rounded() / 10)
            try? await Task.sleep(nanoseconds: 1_500_000_000)   // waveforms load
            guard let sv = timeline.scrollView else { throw EditorError.invalid("no timeline scroll view") }

            // Scrolling across the timeline at a working zoom.
            timeline.pixelsPerSecond = 60
            let clips = project?.tracks.first?.clips ?? []
            #if DEBUG
            guard let session = await runtime.editor.session, openSession === session,
                  clips.count == cuts, !clips.isEmpty else {
                throw EditorError.invalid("the cuts did not load")
            }
            sv.contentView.scroll(to: .zero)
            let visible = timeline.visibleTimes
            let seen = clips.filter { visible.start <= $0.start && $0.end <= visible.end }
            let pool = seen.count > 10 ? seen : clips
            for shown in [true, false] {
                out[shown ? "withAgentPlayhead" : "withoutAgentPlayhead"] = try await burst(pool, shown: shown)
                // Both passes start with the same cuts and the same audio values.
                try await session.undo(whole: true)
                await load(session)
                try await Task.sleep(nanoseconds: 500_000_000)
            }
            #endif
            let width = timeline.bounds.width - sv.contentSize.width
            out["scroll"] = Self.summary(timed(240) { i in
                sv.contentView.scroll(to: NSPoint(x: width * CGFloat(i) / 240, y: 0))
                sv.reflectScrolledClipView(sv.contentView)
            })

            // Zooming in and out around the middle of the view.
            sv.contentView.scroll(to: NSPoint(x: width / 2, y: 0))
            let mid = sv.contentView.bounds.midX
            out["zoom"] = Self.summary(timed(120) { i in
                timeline.zoom(by: i < 60 ? 1.08 : 1 / 1.08, anchorX: mid)
            })

            // Dragging a clip and trimming one, then putting things back.
            timeline.pixelsPerSecond = 60
            // A file held over the main track: the gap opens before and after
            // the clip under it by turns, and all later clips glide.
            if clips.count > 20 {
                sv.contentView.scroll(to: .zero)
                sv.reflectScrolledClipView(sv.contentView)
                let held = HandDrag(self, urls: [URL(fileURLWithPath: path)]), c = clips[3]
                out["holdFile"] = Self.summary(timed(120) { i in
                    held.hold(at: c.start + Time(seconds: c.duration.seconds * (i / 6 % 2 == 0 ? 0.3 : 0.7)), main)
                    timeline.step(1 / 60.0)
                })
                held.cancel()
            }
            if clips.count > 20, let a = timeline.point(at: clips[10].start + Time(seconds: clips[10].duration.seconds / 2), track: main) {
                sv.contentView.scroll(to: NSPoint(x: max(0, a.x - 300), y: 0))
                sv.reflectScrolledClipView(sv.contentView)
                timeline.mouseDown(with: perfEvent(.leftMouseDown, a))
                out["dragClip"] = Self.summary(timed(120) { i in
                    timeline.mouseDragged(with: self.perfEvent(.leftMouseDragged, NSPoint(x: a.x + CGFloat(i) * 2, y: a.y + 40)))
                })
                // Let go where it started: nothing changes.
                timeline.mouseUp(with: perfEvent(.leftMouseUp, a))
                if let e = timeline.point(at: clips[12].end, track: main) {
                    let grab = NSPoint(x: e.x - 2, y: e.y)
                    timeline.mouseDown(with: perfEvent(.leftMouseDown, grab))
                    out["trim"] = Self.summary(timed(120) { i in
                        timeline.mouseDragged(with: self.perfEvent(.leftMouseDragged, NSPoint(x: grab.x - CGFloat(i % 40), y: grab.y)))
                    })
                    timeline.mouseUp(with: perfEvent(.leftMouseUp, grab))
                }
            }

            // The blade going over the cuts at a person's speed, the picture
            // following; then from cut to cut, and how long until the picture is there.
            if clips.count > 40, let on = timeline.point(at: clips[10].start, track: main) {
                sv.contentView.scroll(to: NSPoint(x: max(0, on.x - 300), y: 0))
                sv.reflectScrolledClipView(sv.contentView)
                timeline.tool = .blade
                let made0 = PlayerController.picturesMade
                var draw: [Double] = [], wake: [Double] = [], first: [Double] = []
                for i in 0..<120 {
                    let a = CACurrentMediaTime()
                    timeline.mouseMoved(with: perfEvent(.mouseMoved, NSPoint(x: on.x + CGFloat(i) * 3, y: on.y)))
                    timeline.displayIfNeeded()
                    let b = CACurrentMediaTime()
                    try? await Task.sleep(nanoseconds: 16_000_000)
                    draw.append((b - a) * 1000)
                    wake.append((CACurrentMediaTime() - b) * 1000 - 16)
                }
                let made = PlayerController.picturesMade - made0
                for i in 0..<12 {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    let c = clips[10 + (i * 5) % 9], before = PlayerController.picturesMade, t0 = CACurrentMediaTime()
                    timeline.mouseMoved(with: perfEvent(.mouseMoved, NSPoint(x: timeline.xPosition(c.start + Time(ticks: c.duration.ticks / 2)) + CGFloat(i), y: on.y)))
                    while PlayerController.picturesMade == before, CACurrentMediaTime() - t0 < 2 { try? await Task.sleep(nanoseconds: 1_000_000) }
                    first.append((CACurrentMediaTime() - t0) * 1000)
                }
                out["bladeHover"] = .object(["events": .number(120), "picturesMade": .number(Double(made)), "drawMs": Self.summary(draw),
                                             "lateWakeMs": Self.summary(wake), "untilThePictureMs": Self.summary(first)])
                timeline.mouseExited(with: perfEvent(.mouseMoved, .zero))
                timeline.tool = .select
                try? await Task.sleep(nanoseconds: 500_000_000)
            }

            // Scrubbing: the redraws, then at a person's speed (an event every
            // 16 ms) how many seeks reached their frame while the mouse moved.
            let y = timeline.rulerY
            let x0 = sv.contentView.bounds.minX + 150
            timeline.mouseDown(with: perfEvent(.leftMouseDown, NSPoint(x: x0, y: y)))
            out["scrubDraw"] = Self.summary(timed(120) { i in
                timeline.mouseDragged(with: self.perfEvent(.leftMouseDragged, NSPoint(x: x0 + CGFloat(i) * 3, y: y)))
            })
            timeline.mouseUp(with: perfEvent(.leftMouseUp, NSPoint(x: x0 + 360, y: y)))
            try? await Task.sleep(nanoseconds: 500_000_000)
            // Once zoomed in (a frame or two per event) and once zoomed out
            // (a jump across cuts read from far apart in the file per event).
            for (name, pps) in [("scrubFollow", 60.0), ("scrubFollowZoomedOut", 4.0)] {
                timeline.pixelsPerSecond = pps
                sv.contentView.scroll(to: NSPoint(x: 0, y: 0))
                sv.reflectScrolledClipView(sv.contentView)
                timeline.displayIfNeeded(); planStrip.displayIfNeeded()
                let x0 = sv.contentView.bounds.minX + 150
                timeline.mouseDown(with: perfEvent(.leftMouseDown, NSPoint(x: x0, y: y)))
                let landed0 = runtime.player.seeksLanded
                let made0 = PlayerController.picturesMade
                let t0 = CACurrentMediaTime()
                var draw: [Double] = [], wake: [Double] = []
                for i in 0..<120 {
                    let a = CACurrentMediaTime()
                    timeline.mouseDragged(with: perfEvent(.leftMouseDragged, NSPoint(x: x0 + CGFloat(i) * 3, y: y)))
                    timeline.displayIfNeeded(); planStrip.displayIfNeeded()
                    let b = CACurrentMediaTime()
                    try? await Task.sleep(nanoseconds: 16_000_000)
                    draw.append((b - a) * 1000)
                    wake.append((CACurrentMediaTime() - b) * 1000 - 16)
                }
                let shown = runtime.player.seeksLanded - landed0
                let made = PlayerController.picturesMade - made0
                timeline.mouseUp(with: perfEvent(.leftMouseUp, NSPoint(x: x0 + 357, y: y)))
                let scrubSeconds = CACurrentMediaTime() - t0
                let settled = await waitFor(3) { abs(self.runtime.player.currentTime.seconds - self.timeline.playhead.seconds) < 0.02 }
                out[name] = .object(["events": .number(120), "seeksLanded": .number(Double(shown)), "picturesMade": .number(Double(made)),
                                     "seconds": .number((scrubSeconds * 100).rounded() / 100),
                                     "settlesOnTheLastFrame": .bool(settled),
                                     "drawMs": Self.summary(draw), "lateWakeMs": Self.summary(wake)])
                try? await Task.sleep(nanoseconds: 500_000_000)
            }

            _ = try await perfCall("project.close", [:])
            try? FileManager.default.trashItem(at: dir, resultingItemURL: nil)
        } catch {
            out["error"] = .string("\(error)")
            _ = try? await perfCall("project.close", [:])
            try? FileManager.default.trashItem(at: dir, resultingItemURL: nil)
        }
        if let previous { _ = try? await perfCall("project.open", ["path": .string(previous.path)]) }
        return .object(out)
    }

    private func waitFor(_ seconds: Double = 10, _ ok: () async -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            if await ok() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        } while Date() < end
        return await ok()
    }

    #if DEBUG
    /// The display clock measures intervals between frames, including the
    /// window following each edit. The other timings are synchronous redraws.
    private func burst(_ pool: [Clip], shown: Bool) async throws -> JSONValue {
        let clock = FrameClock()
        presence.hiddenForTest = !shown
        presence.view.drawMs = []
        clock.start(on: timeline)
        defer {
            clock.stop()
            presence.view.drawMs = nil
            presence.hiddenForTest = false
            presence.finish()
        }
        let agent = EditContext(author: Author(kind: .agent, name: "perf", id: "agent-perf"))
        try await EditContext.$current.withValue(agent) {
            _ = try await perfCall("edit.begin", ["title": .string("Quick changes")])
            for i in 0..<50 {
                let c = pool[(i * 7) % pool.count]
                if i % 5 == 4 {
                    _ = try await perfCall("clip.trim", ["id": .string(c.id.raw), "edge": .string("end"), "by": .number(-0.02), "mode": .string("ripple")])
                } else {
                    _ = try await perfCall("clip.setAudio", ["ids": .array([.string(c.id.raw)]), "gainDB": .number(-Double(i % 11 + 1))])
                }
                try await Task.sleep(nanoseconds: 60_000_000)
            }
        }
        try await Task.sleep(nanoseconds: 1_300_000_000)
        let gaps = zip(clock.stamps.dropFirst(), clock.stamps).map { ($0 - $1) * 1000 }
        guard !gaps.isEmpty else { throw EditorError.invalid("show the timeline to measure its frames") }
        return .object(["intervals": Self.summary(gaps), "draw": Self.summary(presence.view.drawMs ?? []),
                        "over25ms": .number(Double(gaps.filter { $0 > 25 }.count))])
    }
    #endif
}

#if DEBUG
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
