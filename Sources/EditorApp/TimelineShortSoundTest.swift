import AppKit
import EditorCore

extension MainWindowController {
    func testShortSound(_ id: EntityID, _ check: (String, Bool, String) -> Void) {
        let t = timeline, original = t.pps
        guard let clip = t.clip(id) else { return }
        t.select([id])
        defer { t.pixelsPerSecond = original; t.scrollView?.contentView.scroll(to: .zero); t.select([]) }
        for width in [44.0, 58, 64] {
            t.pixelsPerSecond = width / clip.duration.seconds
            t.scrollView?.contentView.scroll(to: NSPoint(x: max(0, t.x(clip.start) - t.header - 80), y: 0))
            for side in [TrimClip.Edge.start, .end] {
                guard let p = t.soundPoint(id, side) else { return check("a short fade handle", false, "") }
                let d = HandDrag(self, at: p)
                d.go(by: side == .start ? 7 : -7, 0, .control)
                check("a \(Int(width)) pt sound has a \(side) fade", t.plan?.label.hasPrefix("Fade ") == true, t.plan?.label ?? "")
                d.cancel()
            }
            if let p = t.soundPoint(id, nil) {
                let d = HandDrag(self, at: p)
                d.go(by: 0, 15, .control)
                check("a \(Int(width)) pt sound has a gain line", t.plan?.label.contains("dB") == true, t.plan?.label ?? "")
                d.cancel()
                let trim = HandDrag(self, at: NSPoint(x: t.x(clip.start) + 2, y: p.y + 9))
                if case .trim = t.drag { check("the edge below the fade still trims", true, "") }
                else { check("the edge below the fade still trims", false, "") }
                trim.letGo()
            }
        }
    }
}
