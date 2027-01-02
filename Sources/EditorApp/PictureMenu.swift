import AppKit
import EditorCore
import EditorKit

/// What a right-click on the picture offers, and where a clip's file is.
extension MainWindowController {
    /// The clip the handles on the picture are about: the one the panels show.
    private var shownClip: EntityID? { lastPanelTarget.count == 1 ? lastPanelTarget.first : nil }

    func pictureMenu() -> NSMenu? {
        guard let app = NSApp.delegate as? AppDelegate, project != nil, hasClips else { return nil }
        let menu = NSMenu()
        /// As the menu bar has it, with its key.
        func copy(_ title: String, of item: NSMenuItem?) {
            guard let i = item?.copy() as? NSMenuItem else { return }
            i.title = title
            menu.addItem(i)
        }
        func entry(_ tool: String) -> NSMenuItem? { app.entries.first { ($0.representedObject as? AppDelegate.Entry)?.tool == tool } }
        copy("Save Frame…", of: app.menuItem(for: #selector(AppDelegate.saveFrame(_:))))
        copy("Comment Here…", of: entry("ui.comment"))
        copy("Full-Screen Picture", of: entry("ui.fullPicture"))
        menu.addItem(.separator())
        for (title, action) in [("Crop on Picture", #selector(cropOnPicture(_:))), ("Reset Position", #selector(resetPosition(_:)))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        menu.item(withTitle: "Crop on Picture")?.state = playerView.overlay.isCropping ? .on : .off
        return menu
    }

    /// Whether the clip on the picture can be moved and cut here.
    func takesPicture(_ action: Selector?) -> Bool {
        guard takesCommands(), keyCounts("clip.setTransform"), let id = shownClip, let p = project, let (t, c) = try? p.locate(clip: id) else { return false }
        // With nothing chosen it is about the clip that is shown, and asks the same of it.
        if action == #selector(cropOnPicture(_:)) { return playerView.overlay.isCropping || playerView.overlay.problem(.crop, of: id) == nil }
        let clip = p.tracks[t].clips[c]
        return !p.tracks[t].locked && p.tracks[t].kind != .audio && (clip.transform.isMoved || KeyframeProperty.place.contains { clip.keyframes[$0.rawValue] != nil })
    }

    @objc func cropOnPicture(_ sender: Any?) { pictureMode(.crop) }

    /// Puts the handles on the picture, or takes them off. With nothing chosen they are
    /// for the clip the panels show, which is chosen by it.
    func pictureMode(_ m: PictureOverlay.Mode) {
        if timeline.selection.isEmpty, let id = shownClip { timeline.select([id]) }
        if m == .mask { playerView.overlay.toggleMaskMode() } else { playerView.overlay.toggleCropMode() }
    }

    @objc func resetPosition(_ sender: Any?) { effectsPanel.resetPlace() }
}

private extension Transform {
    /// Not in the middle at full size.
    var isMoved: Bool { x != 0.5 || y != 0.5 || scale != 1 || rotation != 0 }
}

extension TimelineView {
    /// Show in Finder on a clip, when its original is here.
    func addReveal(_ c: Clip, to menu: NSMenu) {
        guard let path = owner?.mediaPanel.originals[c.asset] else { return }
        let i = menu.addItem(withTitle: "Show in Finder", action: #selector(menuReveal(_:)), keyEquivalent: "")
        i.target = self
        i.representedObject = URL(fileURLWithPath: path)
    }

    @objc func menuReveal(_ i: NSMenuItem) {
        if let url = i.representedObject as? URL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}
