import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    func testEndValues(_ a: Clip, _ rate: FrameRate, _ check: (String, Bool, String) -> Void) async throws {
        let panel = effectsPanel, picture = playerView.overlay, id = JSONValue.string(a.id.raw)
        let duration = rate.time(ofFrame: 18)
        _ = try await call("clip.setSpeed", ["ids": .array([id]), "speed": .number(a.sourceDuration.seconds / duration.seconds)])
        func key(_ t: Time, _ v: Double) -> JSONValue {
            .object(["time": .number(t.seconds), "value": .number(v), "easing": .string("linear")])
        }
        for (name, from, to) in [("scale", 1.0, 0.32123), ("x", 0.2, 0.5), ("y", 0.2, 0.8), ("rotation", -60, 12.34)] {
            _ = try await call("clip.setKeyframes", ["clip": id, "property": .string(name), "timeBase": .string("source"),
                "keyframes": .array([key(a.sourceStart, from), key(a.sourceEnd, to)])])
        }
        showTab("Effects")
        picture.mode = .transform
        timeline.select([a.id])
        timeline.go(to: a.start)
        _ = await until { self.timeline.pendingSeek == nil && panel.clip?.keyframes.count == 4 && panel.playhead == a.start }
        if let next = await steady({ panel.place?.next }) { await Hands.click(next) }
        let ready = await until {
            self.timeline.pendingSeek == nil && panel.playhead == a.start + duration - rate.frameDuration && picture.rotateHandlePoint != nil
        }
        func end(_ name: String) -> Double? { clip(project, a.id)?.keyframes[name]?.last?.value }
        // Follow the drawn handles out, back to the press and out again. Only
        // the edit starts from the end key. Geometry belongs to the visible frame.
        for (name, start, want) in [("x", 0.5, 0.55), ("scale", 0.32123, 0.2891), ("rotation", 12.34, 17.3)] {
            let n = await steps()
            guard let cs = picture.outlines.first(where: { $0.part == .clip })?.corners, let handle = picture.rotateHandlePoint else {
                return check("Handles for end keys", false, name)
            }
            let center = CGPoint(x: (cs[0].x + cs[2].x) / 2, y: (cs[0].y + cs[2].y) / 2)
            let p: CGPoint, q: CGPoint
            switch name {
            case "scale":
                p = picture.handleCenter(cs[0])
                q = CGPoint(x: p.x + (center.x - p.x) / 10, y: p.y + (center.y - p.y) / 10)
            case "rotation":
                p = handle
                let angle = CGFloat.pi / 36, x = p.x - center.x, y = p.y - center.y
                q = CGPoint(x: center.x + x * cos(angle) - y * sin(angle), y: center.y + x * sin(angle) + y * cos(angle))
            default:
                p = center
                q = CGPoint(x: p.x + picture.canvasRect.width / 20, y: p.y)
            }
            hand(.leftMouseDown, p, in: picture, .command)
            hand(.leftMouseDragged, q, in: picture, .command)
            let first = picture.clip?.keyframes[name]?.last?.value
            hand(.leftMouseDragged, p, in: picture, .command)
            let back = picture.clip?.keyframes[name]?.last?.value
            hand(.leftMouseDragged, q, in: picture, .command)
            hand(.leftMouseUp, q, in: picture, .command)
            _ = await until { picture.drag == nil }
            let edits = await steps() - n
            check("A picture drag starts from the \(name) end key and returns exactly",
                  ready && first == want && back == start && end(name) == want && end("y") == 0.8 && edits == 1,
                  "first \(first ?? -1), back \(back ?? -1), saved \(end(name) ?? -1), y \(end("y") ?? -1), edits \(edits)")
        }

        if let field = await steady({ panel.place?.fields[.scale] }) {
            await typeNumber("300", in: field)
            await Hands.press("return")
        }
        let saved = await until { end("scale") == 3 }
        let slider = await steady({ panel.place?.sliders[.scale] })
        let shown = panel.place?.fields[.scale]?.stringValue
        check("Typing 300 at the end key keeps 300% in Scale", saved && shown == "300%", shown ?? "no field")
        let start = slider?.doubleValue
        if let slider {
            let p = await pull(slider, by: 4)
            hand(.leftMouseUp, p, in: slider)
        }
        let changed = await until { (end("scale") ?? 0) > 3 }
        check("A short slider drag starts from the typed end key", start == 3 && changed, "\(start ?? -1) to \(end("scale") ?? -1)")
    }
}
