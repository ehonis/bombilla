import AppKit
import EditorCore
import EditorKit

/// What the mouse does to a clip: pick it up, or cut it.
enum HandTool: String, CaseIterable { case select, blade }

/// The blade: a line at the frame where a click cuts, on the clip under the
/// mouse or with Shift on every open track. And what the mouse shows while no
/// button is down.
extension TimelineView {
    struct Aim: Equatable {
        var time: Time
        /// The track under the mouse, and all that are cut.
        var track: EntityID
        var tracks: [EntityID]
        /// It caught on something.
        var caught: Bool
    }

    /// A key that went down and what was in the hand before it.
    struct HeldKey {
        var code: UInt16
        var since: TimeInterval
        var before: HandTool
        /// It cut something on the way: that was what it was held for.
        var cut = false
    }

    // MARK: with no button down

    /// Shows what the mouse can take hold of where it is. Also after a scroll
    /// or a key, when the timeline changed under it.
    func hoverAgain(_ keys: NSEvent.ModifierFlags? = nil) {
        guard drag == nil else { return }
        if let keys { modifiers = keys }
        guard let hovering else {
            hoveredClip = nil
            hoverLine(at: nil)
            return point(blade: nil)
        }
        let p = convert(hovering, from: nil), over = hit(p)
        hoveredClip = over?.1.id
        hoverLine(at: p)
        point(blade: tool == .blade ? aim(at: p) : nil)
        cursor(at: p, over).set()
    }

    private func cursor(at p: CGPoint, _ over: (Row, Clip)?) -> NSCursor {
        if let c = headerCursor(at: p) { return c }
        if markEdge(at: p) != nil { return .resizeLeftRight }
        if tool == .blade { return aim != nil ? Self.scissors : over?.0.track.locked == true ? .operationNotAllowed : .arrow }
        if let over, edge(at: p) == nil, let fine = FineMove(modifiers) { return over.0.track.locked ? .operationNotAllowed : fine == .slip ? Self.slip : Self.slide }
        if keyframe(at: p) != nil { return .pointingHand }
        if let h = soundHandle(at: p) { return h.fade == nil ? .resizeUpDown : .resizeLeftRight }
        if edge(at: p) != nil { return .resizeLeftRight }
        guard over?.0.track.locked == false else { return .arrow }
        return modifiers.contains(.option) ? .dragCopy : .openHand
    }

    /// The scissors of the bar, with a dark rim so they show on any clip.
    private static let scissors = cursor("scissors")
    /// The film under a clip goes both ways, or the clip between two others.
    private static let slip = cursor("arrow.left.and.right.square"), slide = cursor("arrow.left.and.right")

    private static func cursor(_ symbol: String) -> NSCursor {
        guard let light = Theme.symbol(symbol, 17, .white, .semibold), let dark = Theme.symbol(symbol, 17, .black, .semibold) else { return .crosshair }
        let size = NSSize(width: light.size.width + 4, height: light.size.height + 4)
        let image = NSImage(size: size, flipped: false) { _ in
            for (dx, dy) in [(1, 0), (3, 0), (0, 2), (4, 2), (1, 4), (3, 4), (2, 0), (2, 4)] as [(CGFloat, CGFloat)] { dark.draw(at: NSPoint(x: dx, y: dy), from: .zero, operation: .sourceOver, fraction: 0.5) }
            light.draw(at: NSPoint(x: 2, y: 2), from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: size.width / 2, y: size.height / 2))
    }

    // MARK: aiming

    /// A piece of a clip narrower than this is not cut off: it could not be
    /// seen, and a second click on a cut would make one.
    private var hair: Time { Time(seconds: Double(3 / pps)) }

    /// Where a click at `p` would cut; nil where it would not, as on a cut that is there.
    private func aim(at p: CGPoint) -> Aim? {
        guard p.y >= rulerBottom, let project, let (r, c) = hit(p), !r.track.locked else { return nil }
        // The ends of the clips beside it are no place to cut.
        let mouse = time(atX: p.x), near = snapped(mouse, excluding: Set(r.track.clips.map(\.id)))
        // What it caught on may lie beyond the clip that is under the mouse.
        let t = near.time >= c.start && near.time <= c.end ? near.time : mouse
        let tracks = Blade.cuts(t, on: r.track.id, all: modifiers.contains(.shift), hair: hair, in: project)
        return tracks.isEmpty ? nil : Aim(time: t, track: r.track.id, tracks: tracks, caught: near.caught == t)
    }

    /// Shows the line there, and the film at that frame in the picture. While
    /// it runs the picture is the film's; after that the next move of the mouse brings the frame back.
    private func point(blade new: Aim?) {
        let paused = owner?.runtime.player.isPlaying != true
        guard new != aim || new != nil && paused && owner?.filmStill.time != new?.time else { return }
        if new?.caught == true, new?.time != aim?.time { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .drawCompleted) }
        aim = new
        needsDisplay = true
        if let new, paused { owner?.filmStill.show(new.time) } else if owner?.filmStill.time != nil { owner?.endTimelineFrame() }
    }

    /// Cuts where the line is. The playhead stays where it was.
    func cut(at p: CGPoint) {
        guard let a = aim(at: p) else {
            if let (r, _) = hit(p), r.track.locked { owner?.show("\(r.track.name) is locked, so nothing was cut") }
            return
        }
        point(blade: nil)
        heldKey?.cut = true
        let session = owner?.openSession, all = modifiers.contains(.shift), hair = hair
        owner?.start { [weak owner] in
            // On the project as it is by then: the click before this one may have cut there.
            await owner?.perform(in: session) { p in
                let tracks = Blade.cuts(a.time, on: a.track, all: all, hair: hair, in: p)
                return tracks.isEmpty ? [] : [SplitAt(time: a.time, tracks: tracks)]
            }
        }
    }

    func drawAim() {
        guard let aim else { return }
        let px = x(aim.time).rounded()
        guard px >= visibleRect.minX + header else { return }
        for r in rows where aim.tracks.contains(r.track.id) {
            NSColor.black.withAlphaComponent(0.6).setFill()
            NSRect(x: px - 2.5, y: r.y, width: 5, height: r.height).fill()
            Theme.you.setFill()
            NSRect(x: px - 1, y: r.y - 1, width: 2, height: r.height + 2).fill()
        }
        // Its time stands on the ruler side of the first track it cuts, out of the way of the clip.
        let tops = rows.filter { aim.tracks.contains($0.track.id) }
        guard let top = tops.first else { return }
        let others = aim.tracks.count > 1 ? "  \(aim.tracks.count) tracks" : ""
        let text = NSMutableAttributedString(string: MainWindowController.format(aim.time), attributes: [.foregroundColor: Theme.text, .font: Theme.digits(12, .semibold)])
        text.append(NSAttributedString(string: others, attributes: [.foregroundColor: Theme.quiet, .font: Theme.digits(12)]))
        let size = text.size(), w = ceil(size.width) + 16, h = ceil(size.height) + 6
        let y = top.y - h - 4 >= rulerBottom ? top.y - h - 4 : tops.last!.y + tops.last!.height + 4
        let box = NSRect(x: min(max(visibleRect.minX + header + 4, px - w / 2), visibleRect.maxX - w - 4), y: y, width: w, height: h)
        let shape = NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6)
        Theme.ground.withAlphaComponent(0.96).setFill()
        shape.fill()
        shape.lineWidth = 1
        Theme.controlHover.setStroke()
        shape.stroke()
        text.draw(at: NSPoint(x: box.minX + 8, y: box.minY + 3))
    }

    // MARK: taking it up and putting it away

    func toolChanged() {
        owner?.dragSettingsChanged(updating: false)
        hoverAgain()
        needsDisplay = true
    }

    /// Escape with nothing held: back to the pointer. False when it was that already.
    func putBladeAway() -> Bool {
        guard tool == .blade else { return false }
        (tool, heldKey) = (.select, nil)
        return true
    }

    /// The window or the app lost the keys and the mouse, or the timeline is out
    /// of sight: the key that holds the blade comes up somewhere else.
    func lookedAway() {
        hovering = nil
        if let k = heldKey {
            heldKey = nil
            if tool == .blade { tool = k.before }
        }
        hoverAgain([])
    }

    /// It came up: a blade that was only held is put away again. A tap keeps it.
    func keyWentUp(_ code: UInt16) {
        guard let k = heldKey, k.code == code else { return }
        heldKey = nil
        if tool == .blade, k.before == .select, k.cut || ProcessInfo.processInfo.systemUptime - k.since > 0.3 { tool = .select }
    }
}
