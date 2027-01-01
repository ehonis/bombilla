import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    func testColorPictures(_ check: (String, Bool, String) -> Void) async throws {
        guard let clips = project?.tracks.first(where: { $0.kind == .main })?.clips, clips.count >= 2 else {
            return check("Two clips for the Color strip", false, "")
        }
        let first = clips[0], second = clips[1], saved = timeline.playhead
        let strip = colorPlace.strip, gallery = inspector.gallery
        showTab("Color")
        timeline.select([first.id])
        _ = await until { self.lastPanelTarget == [first.id] && !gallery.names.isEmpty }
        let fitted = fittedPicture(CGSize(width: 540, height: 960), in: CGRect(x: 0, y: 0, width: 96, height: 54))
        check("Portrait thumbnails keep the whole frame", fitted.height == 54 && fitted.midX == 48 && fitted.width < 31, "")
        let items = strip.accessibilityChildren() as? [ChoiceElement] ?? []
        let shapes = zip(clips, items).allSatisfy { clip, item in
            guard let video = project?.media.first(where: { $0.id == clip.asset })?.info.video else { return true }
            let r = item.accessibilityFrame()
            return abs(r.width - r.height * CGFloat(video.width) / CGFloat(video.height)) < 1
        }
        check("VoiceOver follows each clip’s own aspect ratio", !items.isEmpty && shapes, "")
        if let settings = project?.settings, settings.height > settings.width {
            check("Portrait looks have room for a full-height picture and its name", gallery.tile(0).height >= 88 && gallery.tile(0).width >= 60, "\(gallery.tile(0))")
        }
        let looks = gallery.accessibilityChildren() as? [ChoiceElement] ?? []
        check("Every clip and look has a named VoiceOver action with a frame",
              items.count == clips.count && looks.count == gallery.names.count + 1
                  && (items + looks).allSatisfy { !$0.accessibilityFrame().isEmpty && $0.accessibilityLabel()?.isEmpty == false }
                  && looks.first?.accessibilityLabel() == "Original" && items.first?.accessibilityLabel()?.contains(Self.format(first.start)) == true,
              "\(items.count) clips, \(looks.count) looks")
        comeForward()
        window?.makeFirstResponder(strip)
        await Hands.press("right")
        let waiting = timeline.selection == [first.id] && timeline.playhead == saved
        await Hands.press("return")
        let moved = await until { self.timeline.selection == [second.id] && self.timeline.playhead == second.start }
        check("Arrows browse clips and Return selects and seeks", waiting && moved, "")
        let pressed = items.first?.accessibilityPerformPress() == true
        let back = await until { self.lastPanelTarget == [first.id] && self.timeline.playhead == first.start }
        check("Press on a clip selects and seeks", pressed && back, "")
        let before = await steps()
        if looks.count > 1 { _ = looks[1].accessibilityPerformPress() }
        let applied = await until { self.inspector.shownLook?.name == gallery.names.first }
        check("Press on a look applies it", applied && gallery.accessibilitySelectedChildren()?.count == 1, "")
        _ = looks.first?.accessibilityPerformPress()
        let clear = await until { self.inspector.shownLook == nil }
        check("Press on Original clears the clip look", clear, "")
        window?.makeFirstResponder(gallery)
        await Hands.press("right")
        let browsed = gallery.cursor == 1 && inspector.shownLook == nil
        await Hands.press("return")
        let used = await until { self.inspector.shownLook?.name == gallery.names.first }
        check("Arrows browse looks and Return applies one", browsed && used, "")
        let changes = await steps() - before
        for _ in 0..<changes { _ = try await call("history.undo", [:]) }
        _ = try await call("player.seek", ["time": .number(saved.seconds)])
        window?.makeFirstResponder(nil)
    }
}
