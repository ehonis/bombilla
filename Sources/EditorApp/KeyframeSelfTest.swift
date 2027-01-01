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
