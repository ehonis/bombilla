import AppKit
import Posting

/// What the window tells `Sight`. It only gathers; `Sight` decides.
extension SharePlace {
    /// What there is between the person and the posts now.
    func sight() -> Sight {
        var s = Sight()
        guard let window = view.window, let model = (NSApp.delegate as? AppDelegate)?.posting else { return s }
        let sheet = window.attachedSheet
        // Another alert can be over the window while a question about the post waits for its turn.
        s.question = sheet == nil ? .none : model.confirming != nil && sheet === model.question ? .aboutThisPost : .other
        let front = s.question == .aboutThisPost ? sheet ?? window : window
        s.isActive = NSApp.isActive
        s.isOut = window.isVisible && !window.isMiniaturized && window.isOnActiveSpace
        s.isKey = front.isKeyWindow
        s.showsPosts = showsPosts
        s.words = front === window ? window.convertToScreen(posts.convert(posts.bounds, to: nil)) : front.frame
        let full = window.styleMask.contains(.fullScreen)
        s.screens = NSScreen.screens.map { full ? $0.frame : $0.visibleFrame }
        s.over = front.inFrontOfIt + (front === window ? posts.inFrontOfIt : [])
        #if DEBUG
        pretend?(&s)
        #endif
        return s
    }
}

private extension NSWindow {
    /// Where the app's other windows are that this one is behind, as the window server has them:
    /// popovers, menus, alerts and windows of their own. One that nobody can place counts as everywhere.
    var inFrontOfIt: [CGRect] {
        let all = NSWindow.windowNumbers(options: []) ?? []
        guard let i = all.firstIndex(where: { $0.intValue == windowNumber }) else { return [.infinite] }
        return all[..<i].compactMap { n in
            guard let w = NSApp.window(withWindowNumber: n.intValue) else { return Self.place(of: n.intValue) }
            return w.alphaValue > 0 ? w.frame : nil
        }
    }
}

extension NSWindow {
    /// Where the window server has a window, also one the app does not know as its own: the app in
    /// use has the menu bar's in its list. One that just opened may not be in its place yet.
    static func place(of number: Int) -> CGRect {
        var id = UnsafeRawPointer(bitPattern: UInt(number))
        guard let one = withUnsafeMutablePointer(to: &id, { CFArrayCreate(nil, $0, 1, nil) }),
              let info = (CGWindowListCreateDescriptionFromArray(one) as? [[String: Any]])?.first,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: bounds), let main = NSScreen.screens.first else { return .infinite }
        // The window server counts from the top of the first screen, the app from its bottom.
        return CGRect(x: r.minX, y: main.frame.maxY - r.maxY, width: r.width, height: r.height)
    }
}

private extension NSView {
    /// Where on the screen something in the same window is drawn over this view or what it is in:
    /// a message, or whatever else is put there one day.
    var inFrontOfIt: [CGRect] {
        guard let window else { return [.infinite] }
        var out: [CGRect] = [], v: NSView = self
        while let up = v.superview {
            if let i = up.subviews.firstIndex(of: v) {
                for o in up.subviews[(i + 1)...] where !o.isHidden && o.alphaValue > 0 { out.append(window.convertToScreen(o.convert(o.bounds, to: nil))) }
            }
            v = up
        }
        return out
    }
}
