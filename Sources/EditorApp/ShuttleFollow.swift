import AppKit
import EditorCore
import EditorKit

/// Page at either edge. A horizontal move since our last page belongs to
/// the person. Leave that page alone until playback reaches it.
@MainActor
struct ShuttleFollow {
    private var origin: CGFloat?
    private var waiting = false

    mutating func update(_ timeline: TimelineView, enabled: Bool) {
        guard enabled, timeline.playing, timeline.window != nil, let scroll = timeline.scrollView else {
            origin = nil
            return
        }
        let clip = scroll.contentView, visible = clip.bounds
        let x = timeline.x(timeline.playhead)
        if origin == nil { waiting = false }
        else if origin != visible.minX { waiting = true }
        defer { origin = clip.bounds.minX }
        let left = visible.minX + timeline.header
        if x >= left && x < visible.maxX {
            waiting = false
        } else if !waiting {
            let start = x < left ? x - visible.width + 40 : x - timeline.header - 40
            clip.scroll(to: NSPoint(x: max(0, start), y: visible.minY))
            scroll.reflectScrolledClipView(clip)
        }
    }
}

extension MainWindowController {
    func playbackTools() -> [Tool] {
        let w = AppBox(value: self)
        return [
            Tool("ui.followPlayhead", .manage, "Page the timeline during playback. Scrolling by hand suspends it until the playhead comes back or playback starts again.", [
                Parameter("on", .boolean, "Omit to toggle"),
            ]) { editor, args in
                let on = try args.bool("on")
                try editor.settings.update { $0.timeline.followPlayhead = on ?? !$0.timeline.followPlayhead }
                return .object(["on": .bool(editor.settings.current.timeline.followPlayhead)])
            },
            Tool("ui.fullPicture", .manage, "Show just the film on the editor display. Escape returns to the same place.", [
                Parameter("on", .boolean, "Omit to toggle"),
            ]) { _, args in
                let on = try args.bool("on")
                return try await MainActor.run {
                    let owner = w.value
                    try owner.showFullPicture(on ?? (owner.fullPicture == nil))
                    return .object(["on": .bool(owner.fullPicture != nil)])
                }
            },
        ]
    }
}
