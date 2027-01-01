import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    func testKeyframeNavigation(_ clip: Clip, _ check: (String, Bool, String) -> Void) async throws {
        let saved = timeline.playhead, id = JSONValue.string(clip.id.raw)
        let rate = project?.settings.frameRate ?? .fps30
        let middle = (clip.start + Time(seconds: clip.duration.seconds / 2)).snapped(to: rate)
        let between = (clip.start + Time(seconds: clip.duration.seconds / 4)).snapped(to: rate)
        showTab("Effects")
        timeline.select([clip.id])
        func key(_ t: Time, _ ease: String) -> JSONValue {
            .object(["time": .number(t.seconds), "value": .number(0.5), "easing": .string(ease)])
        }
        _ = try await call("clip.setKeyframes", ["clip": id, "property": .string("x"), "keyframes": .array([key(clip.start, "linear"), key(middle, "hold")])])
        _ = try await call("clip.setKeyframes", ["clip": id, "property": .string("y"), "keyframes": .array([key(middle, "ease")])])
        _ = try await call("player.seek", ["time": .number(between.seconds)])
        let panel = effectsPanel
        let ready = await until { panel.playhead == between && panel.place?.next.isEnabled == true }
        check("Between keys, easing is for new keys", ready && panel.place?.scope.stringValue == "New keys", "")
        panel.place?.previous.performClick(nil)
        let back = await until { panel.playhead == clip.start }
        check("Previous finds the first key and its Linear easing",
              back && panel.place?.previous.isEnabled == false && panel.place?.easing.selectedIndex == 0, "")
        panel.place?.next.performClick(nil)
        let forward = await until { panel.playhead == middle }
        check("Next finds two mixed keys with no easing selected",
              forward && panel.place?.next.isEnabled == false && panel.place?.scope.stringValue == "2 keys" && panel.place?.easing.selectedIndex == nil, "")
        let n = await steps()
        panel.place?.easing.onSelect?(0)
        let changed = await until { panel.navigation.here.count == 2 && panel.navigation.here.allSatisfy { $0.key.easing == .linear } }
        let edits = await steps() - n
        check("Changing the easing of both keys takes one undo", changed && edits == 1, "\(edits)")
        for _ in 0..<(2 + edits) { _ = try await call("history.undo", [:]) }
        _ = try await call("player.seek", ["time": .number(saved.seconds)])
        _ = await until { self.clip(self.project, clip.id) == clip && self.timeline.playhead == saved }
    }
}

extension MainWindowController {
    func testKeyEdits(_ a: Clip, _ b: Clip, _ rate: FrameRate, _ check: (String, Bool, String) -> Void) async throws {
        let panel = effectsPanel, picture = playerView.overlay
        func key(_ c: Clip, _ property: String, _ t: Time, _ value: Double) async throws {
            _ = try await call("clip.setKeyframes", ["clip": .string(c.id.raw), "property": .string(property),
                "keyframes": .array([.object(["time": .number(t.seconds), "value": .number(value), "easing": .string("linear")])])])
        }
        func position() -> String {
            "panel \(panel.playhead.ticks), timeline \(timeline.playhead.ticks), pendingSeek \(timeline.pendingSeek.map { String($0.ticks) } ?? "nil"), player \(runtime.player.currentTime.ticks)"
        }
        func arrived(_ t: Time) -> Bool {
            panel.playhead == t && timeline.playhead == t && timeline.pendingSeek == nil && runtime.player.currentTime == t
        }
        func seek(_ t: Time, _ c: Clip) async throws {
            let revision = await steps()
            _ = await until { self.runtime.player.revision == revision && self.timeline.pendingSeek == nil }
            _ = try await call("player.seek", ["time": .number(t.seconds)])
            timeline.select([c.id])
            _ = await until { panel.selection == [c.id] && arrived(t) && panel.place != nil }
        }
        func diamond(_ p: KeyframeProperty) async {
            if let button = await steady({ panel.place?.keys[p] }) { await Hands.click(button) }
        }
        func dragCorner() -> String {
            let at = position()
            guard let corner = picture.outlines.first(where: { $0.part == .clip })?.corners.first else { return "no corner, " + at }
            let p = picture.handleCenter(corner)
            let q = NSPoint(x: p.x + (picture.bounds.midX - p.x) / 5, y: p.y + (picture.bounds.midY - p.y) / 5)
            hand(.leftMouseDown, p, in: picture)
            let down = picture.drag?.time.ticks
            hand(.leftMouseDragged, q, in: picture)
            hand(.leftMouseUp, q, in: picture)
            return "\(at), drag \(down.map(String.init) ?? "missed")"
        }
        picture.mode = .transform
        try await key(b, "scale", b.start, 1)
        try await seek(a.start, b)
        let before = panel.place?.keys[.scale]?.keyframeState == .here && panel.place?.scope.stringValue == "1 key"
        if let slider = await steady({ panel.place?.sliders[.scale] }) {
            let p = await pull(slider, by: 18)
            hand(.leftMouseUp, p, in: slider)
        }
        let changed = await until { self.clip(self.project, b.id)?.keyframes["scale"]?.first?.value ?? 0 > 1 }
        await diamond(.scale)
        let gone = await until(1) { self.clip(self.project, b.id)?.keyframes["scale"] == nil }
        check("Before a clip the diamond shows, edits and removes its first key", before && changed && gone, "")
        try await seek(b.end + rate.frameDuration, b)
        await diamond(.opacity)
        let last = await until(1) { self.clip(self.project, b.id)?.keyframes["opacity"]?.first?.time == b.sourceEnd - rate.frameDuration }
        let shown = panel.place?.keys[.opacity]?.keyframeState == .here
        await diamond(.opacity)
        let removed = await until(1) { self.clip(self.project, b.id)?.keyframes["opacity"] == nil }
        check("Past a clip the diamond sets and removes a key on its last frame", last && shown && removed, "")

        try await seek(b.start, b)
        timeline.select([a.id, b.id])
        _ = await until { panel.selection.count == 2 }
        await diamond(.opacity)
        let both = await until { panel.place?.scope.stringValue == "2 keys" }
        check("At a cut each selected clip gets its own nearest frame", both
              && clip(project, a.id)?.keyframes["opacity"]?.first?.time == a.sourceEnd - rate.frameDuration
              && clip(project, b.id)?.keyframes["opacity"]?.first?.time == b.sourceStart
              && panel.place?.previous.isEnabled == true && panel.place?.next.isEnabled == false, "")
        await diamond(.opacity)
        _ = await until { panel.navigation.here.isEmpty }

        let t = a.start + Time(seconds: 1)
        try await key(a, "x", t, 0.5)
        try await key(a, "scale", a.start, 0.7)
        try await seek(t, a)
        await diamond(.y)
        let linear = await until(1) { self.clip(self.project, a.id)?.keyframes["y"]?.first?.easing == .linear }
        check("The Y diamond takes Linear from X", linear && panel.place?.easing.selectedIndex == 0, "")
        await diamond(.y)
        let ready = await until {
            arrived(t) && self.clip(self.project, a.id)?.keyframes["y"] == nil && panel.place?.scope.stringValue == "1 key"
                && picture.outlines.contains { $0.part == .clip }
        }
        let first = ready ? dragCorner() : position()
        let added = await until(1) { picture.drag == nil && self.clip(self.project, a.id)?.keyframes["scale"]?.count == 2 }
        let scale = clip(project, a.id)?.keyframes["scale"] ?? []
        check("A picture drag takes Linear from X", ready && added && panel.place?.easing.selectedIndex == 0
              && scale.last?.time == a.sourceTime(at: t) && scale.last?.easing == .linear, "ready \(ready), \(first), \(scale)")

        let odd = rate.time(ofFrame: 13)
        try await key(a, "scale", a.start + odd, 0.7)
        _ = try await call("clip.setSpeed", ["ids": .array([.string(a.id.raw)]), "speed": .number(2)])
        try await seek(a.start, a)
        let target = a.start + rate.time(ofFrame: 6)
        if let next = await steady({ panel.place?.next }) { await Hands.click(next) }
        let stepped = await until {
            arrived(target) && panel.place?.keys[.scale]?.keyframeState == .here && picture.outlines.contains { $0.part == .clip }
        }
        let second = stepped ? dragCorner() : position()
        _ = await until { picture.drag == nil }
        let keys = clip(project, a.id)?.keyframes["scale"] ?? []
        check("After Next at 2× a corner drag updates the odd frame in place", stepped && keys.count == 1
              && keys.first?.time == a.sourceStart + odd && keys.first?.value != 0.7, "stepped \(stepped), \(second), \(keys)")

        // Keep the seek task queued on the main actor until the gesture ends.
        // A ruler click and Next can both arrive before the player catches up.
        try await seek(t, a)
        timeline.go(to: a.start)
        let atStart = panel.playhead == a.start && panel.place?.scope.stringValue == "New keys"
        if let next = panel.place?.next, next.isEnabled { next.sendAction(next.action, to: next.target) }
        let here = runtime.player.currentTime == t && timeline.pendingSeek == target && timeline.playhead == target
            && panel.playhead == target && panel.place?.keys[.scale]?.keyframeState == .here
        let pending = dragCorner()
        let landed = await until { picture.drag == nil && arrived(target) }
        let after = clip(project, a.id)?.keyframes["scale"] ?? []
        check("Next supersedes a pending scrub before a picture drag", atStart && here && landed && after.count == 1
              && after.first?.time == a.sourceStart + odd && after.first?.value != keys.first?.value,
              "start \(atStart), stepped \(here), \(pending), landed \(landed), \(after)")
    }
}
