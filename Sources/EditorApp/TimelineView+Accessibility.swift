import AppKit
import EditorCore
import EditorKit

/// VoiceOver exposure for the timeline: each track is a group containing its
/// lock, mute, solo and hide checkboxes and its clips (name, start, length, selected).
extension TimelineView {
    override func isAccessibilityElement() -> Bool { false }

    override func accessibilityRole() -> NSAccessibility.Role? { .group }

    override func accessibilityLabel() -> String? { "Timeline" }

    override func accessibilityChildren() -> [Any]? {
        var kept: [TimelineElement.What: TimelineElement] = [:]
        func element(_ what: TimelineElement.What) -> TimelineElement {
            let e = spoken[what] ?? TimelineElement(what, in: self)
            kept[what] = e
            return e
        }
        let tracks = rows.filter { $0.track.id != ids.overlay && $0.track.id != ids.sound }.map { r in
            let t = element(.track(r.track.id))
            t.parts = headerButtons(r).map { element(.flag(r.track.id, $0.0)) } + r.track.clips.map { element(.clip($0.id)) }
            for p in t.parts { p.owner = t }
            return t
        }
        let marks = markedRange == nil ? [] : [element(.marks)]
        spoken = kept
        return tracks + marks + (waiting.map { [$0] } ?? [])
    }

    fileprivate func row(_ id: EntityID) -> Row? { rows.first { $0.track.id == id } }

    fileprivate func rowAndClip(_ id: EntityID) -> (Row, Clip)? {
        for r in rows { if let c = r.track.clips.first(where: { $0.id == id }) { return (r, c) } }
        return nil
    }

    /// The name a clip is spoken with; a file's without its ending.
    fileprivate func spokenName(_ c: Clip) -> String {
        guard let asset = try? shown?.asset(c.asset) else { return c.asset.raw }
        return asset.layer == nil && !asset.isHyperFrames ? (asset.name as NSString).deletingPathExtension : asset.name
    }
}

/// One track, one of its switches or one clip, as VoiceOver sees it. It holds
/// only which one it is: VoiceOver keeps elements, so everything it says and
/// does is looked up when asked.
final class TimelineElement: NSAccessibilityElement {
    enum What: Hashable { case marks, track(EntityID), flag(EntityID, TimelineView.TrackFlag), clip(EntityID) }

    private let what: What
    private weak var timeline: TimelineView?
    fileprivate weak var owner: TimelineElement?
    fileprivate var parts: [TimelineElement] = []

    @MainActor
    init(_ what: What, in timeline: TimelineView) {
        (self.what, self.timeline) = (what, timeline)
        super.init()
    }

    /// macOS asks on the main thread, though the protocol does not say so.
    private func ask<T: Sendable>(_ answer: @MainActor (TimelineView) -> T?) -> T? {
        let view = timeline
        return MainActor.assumeIsolated { view.flatMap(answer) }
    }

    override func accessibilityRole() -> NSAccessibility.Role? {
        switch what { case .marks: .staticText; case .track: .group; case .flag: .checkBox; case .clip: .button }
    }

    override func accessibilityParent() -> Any? { owner ?? timeline }
    override func accessibilityChildren() -> [Any]? { parts }

    override func accessibilityLabel() -> String? {
        let what = what
        return ask { view in
            switch what {
            case .marks:
                guard let m = view.markedRange else { return nil }
                return "In \(MainWindowController.format(m.start)), out \(MainWindowController.format(m.end))"
            case .track(let id):
                guard let row = view.row(id) else { return nil }
                let t = row.track
                return "\(t.name), \(t.kind.rawValue) track, \(t.clips.count) \(t.clips.count == 1 ? "clip" : "clips"), height \(Int(row.height)) points"
            case .flag(let id, let flag):
                let verb = switch flag { case .solo: "Solo"; case .locked: "Lock"; case .muted: "Mute"; case .hidden: "Hide" }
                return view.row(id).map { "\(verb) \($0.track.name)" }
            case .clip(let id):
                guard let (_, c) = view.rowAndClip(id) else { return nil }
                return "\(view.spokenName(c)), starts at \(MainWindowController.format(c.start)), length \(MainWindowController.format(c.duration))"
                    + (view.selection.contains(id) ? ", selected" : "")
            }
        }
    }

    override func accessibilityValue() -> Any? {
        let what = what
        switch what {
        case .track, .marks: return nil
        case .clip: return isAccessibilitySelected() ? "Selected" : "Not selected"
        case .flag(let id, let flag):
            let on = ask { view in
                view.row(id).map { r in TimelineView.isOn(flag, r.track) }
            }
            return on.map { NSNumber(value: $0) }
        }
    }

    override func isAccessibilitySelected() -> Bool {
        guard case .clip(let id) = what else { return false }
        return ask { $0.selection.contains(id) } ?? false
    }

    override func accessibilityFrame() -> NSRect {
        let what = what
        return ask { view -> NSRect? in
            let place: NSRect? = switch what {
            case .marks: view.markedRange.map { NSRect(x: view.x($0.start), y: view.rulerTop, width: view.x($0.end) - view.x($0.start), height: TimelineView.timesHeight) }
            case .track(let id): view.row(id).map { NSRect(x: view.visibleRect.minX, y: $0.y, width: view.visibleRect.width, height: $0.height) }
            case .flag(let id, let flag): view.row(id).flatMap { r in view.headerButtons(r).first { $0.0 == flag }?.1 }
            case .clip(let id): view.rowAndClip(id).map { view.clipRect($0.1, in: $0.0) }
            }
            return place.map { NSAccessibility.screenRect(fromView: view, rect: $0) }
        } ?? .zero
    }

    override func accessibilityPerformPress() -> Bool {
        let what = what
        return ask { view in
            switch what {
            case .track, .marks: return false
            case .flag(let id, let flag):
                guard let t = view.row(id)?.track else { return false }
                view.toggle(flag, of: t)
            case .clip(let id):
                guard view.rowAndClip(id) != nil else { return false }
                view.select([id])
            }
            return true
        } ?? false
    }
}
