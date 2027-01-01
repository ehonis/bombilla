import AppKit
import EditorCore
import EditorKit

/// Only a wheel, a trackpad or the horizontal scroller can take over
/// paging. Zoom and layout also move the clip view, without user scrolling.
final class TimelineScroll: NSScrollView {
    var byHand = false

    override func scrollWheel(with event: NSEvent) {
        let before = contentView.bounds.minX
        super.scrollWheel(with: event)
        // A trackpad may deliver the movement after this event returns.
        if event.scrollingDeltaX != 0 || before != contentView.bounds.minX { byHand = true }
    }

    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        if let scroller = horizontalScroller, scroller.hitPart != .noPart,
           let kind = NSApp.currentEvent?.type, kind == .leftMouseDown || kind == .leftMouseDragged { byHand = true }
    }
}

/// Page at either edge, leaving a manual scroll alone until playback reaches it.
@MainActor
struct ShuttleFollow {
    private var waiting = false

    mutating func update(_ timeline: TimelineView, enabled: Bool) {
        guard let scroll = timeline.scrollView as? TimelineScroll else { return }
        defer { scroll.byHand = false }
        guard enabled, timeline.playing, timeline.window != nil else {
            waiting = false
            return
        }
        let clip = scroll.contentView, visible = clip.bounds
        let x = timeline.x(timeline.playhead)
        if scroll.byHand { waiting = true }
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
