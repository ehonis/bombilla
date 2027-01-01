import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    func testKeyframeBoundaries(_ a: Clip, _ b: Clip, _ rate: FrameRate, _ check: (String, Bool, String) -> Void) async throws {
        let panel = effectsPanel
        func scale(_ c: Clip) -> [Keyframe] { clip(project, c.id)?.keyframes["scale"] ?? [] }
        func set(_ c: Clip, _ keys: [Keyframe]) async throws {
            _ = try await call("clip.setKeyframes", ["clip": .string(c.id.raw), "property": .string("scale"), "timeBase": .string("source"),
                "keyframes": .array(keys.map { .object(["time": .number($0.time.seconds), "value": .number($0.value), "easing": .string($0.easing.rawValue)]) })])
            _ = await until { scale(c) == keys }
        }
        func select(_ clips: [Clip], at t: Time) async {
            let ids = clips.map(\.id)
            timeline.select(ids)
            timeline.go(to: t)
            _ = await until { self.timeline.pendingSeek == nil && panel.playhead == t && Set(panel.selection) == Set(ids) }
        }
        func diamond() async {
            // On a fresh panel the Scale diamond can start below the scroll view.
            // Bring it into view before waiting for the controls to settle.
            guard let window, await front(window), let button = await steady({
                window.layoutIfNeeded()
                let key = panel.place?.keys[.scale]
                if let key { key.scrollToVisible(key.bounds) }
                return key
            }) else { return check("Scale diamond ready for a click", false, "No active window or button") }
            let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            guard window.contentView?.superview?.hitTest(point) === button else {
                return check("Scale diamond ready for a click", false, "Miss at \(point), visible \(button.visibleRect)")
            }
            await Hands.click(button)
        }
        func zoom(_ c: Clip) -> [Keyframe] {
            [Keyframe(time: c.sourceStart, value: 0.6, easing: .linear), Keyframe(time: c.sourceEnd, value: 0.812345, easing: .linear)]
        }

        // The other clip is ahead of the playhead, then behind it. Its last
        // visible value differs from the stored end key by part of a frame.
        for (under, other, edge) in [(a, b, "first"), (b, a, "end")] {
            let t = under.start + Time(seconds: 1), original = zoom(other)
            try await set(other, original)
            await select([under, other], at: t)
            let partial = panel.place?.keys[.scale]?.keyframeState == .animatedElsewhere
            let n = await steps()
            await diamond()
            let added = await until(1) { scale(under).first?.time == under.sourceTime(at: t) }
            let edits = await steps() - n
            check("A partial diamond adds only the missing key and keeps the other clip’s \(edge) key",
                  partial && added && edits == 1 && scale(other) == original && panel.place?.keys[.scale]?.keyframeState == .here,
                  "partial \(partial), edits \(edits), under \(scale(under)), other \(scale(other))")
            await diamond()
            let kept = edge == "first" ? original[1] : original[0]
            let removed = await until(1) { scale(under).isEmpty && scale(other) == [kept] }
            check("A full diamond removes both keys including the \(edge) key", removed, "\(scale(under)), \(scale(other))")
            try await set(under, [])
            try await set(other, [])
        }

        func speed(_ speed: Double) async throws {
            _ = try await call("clip.setSpeed", ["ids": .array([.string(a.id.raw)]), "speed": .number(speed)])
            _ = await until { self.clip(self.project, a.id)?.speed == speed }
        }
        for (factor, extra) in [(1, false), (2, false), (2, true)] {
            if factor == 2 && !extra { try await speed(2) }
            guard let c = clip(project, a.id) else { return check("Clip for end keys", false, "") }
            let last = c.end - rate.frameDuration
            var keys = zoom(c)
            if extra { keys.insert(Keyframe(time: c.sourceTime(at: last), value: 0.7, easing: .hold), at: 1) }
            try await set(c, keys)
            await select([c], at: c.start)
            if let next = await steady({ panel.place?.next }) { await Hands.click(next) }
            let arrived = await until { self.timeline.pendingSeek == nil && panel.playhead == last && self.timeline.playhead == last }
            let shown = panel.place?.scope.stringValue == "1 key" && panel.place?.keys[.scale]?.keyframeState == .here
                && panel.place?.easing.selectedIndex == (extra ? 2 : 0) && panel.place?.next.isEnabled == false
            if let slider = await steady({ panel.place?.sliders[.scale] }) {
                let p = await pull(slider, by: 18)
                hand(.leftMouseUp, p, in: slider)
            }
            _ = await until { scale(c) != keys }
            let changed = scale(c)
            var expected = keys
            if changed.count == keys.count { expected[1].value = changed[1].value }
            let which = extra ? "last-frame key before the end key" : "end key"
            check("At \(factor)× Next shows and edits the \(which) in place",
                  arrived && shown && changed == expected && changed != keys, "arrived \(arrived), shown \(shown), \(changed)")
            await diamond()
            if extra {
                let revealed = await until(1) { scale(c) == zoom(c) && panel.place?.easing.selectedIndex == 0 }
                check("Removing the last-frame key reveals the untouched end key", revealed, "\(scale(c))")
                await diamond()
            }
            let removed = await until(1) { scale(c) == [keys[0]] && panel.place?.keys[.scale]?.keyframeState == .animatedElsewhere }
            let name = extra ? "The diamond removes the revealed end key" : "The diamond removes the end key at \(factor)×"
            check(name, removed, "\(scale(c))")
        }
        try await speed(1)
        try await set(a, [])
    }
}
