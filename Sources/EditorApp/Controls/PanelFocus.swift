import AppKit

/// Where the keyboard is in a panel that is about to be built again, so it can
/// be there afterwards: a field half typed in, or a slider being nudged with
/// the arrows.
@MainActor
struct PanelFocus {
    private var key: String
    /// Set when something was typed: a field that is only in focus shows what
    /// an agent or an undo just made of its value.
    private var text: String?
    private var range = NSRange(location: 0, length: 0)
    private var whole = true

    /// Takes the keyboard out of `panel`. A field gives up what was typed
    /// without setting it: taking a field away would otherwise end its editing
    /// and write a half-typed number, by then maybe to another clip.
    static func take(from panel: NSView) -> PanelFocus? {
        guard let window = panel.window, let responder = window.firstResponder as? NSView else { return nil }
        if let editor = responder as? NSTextView, editor.isFieldEditor {
            guard let field = editor.delegate as? NSTextField, field.isDescendant(of: panel) else { return nil }
            var focus = PanelFocus(key: name(of: field) ?? "", range: editor.selectedRange())
            focus.whole = focus.range.length == (editor.string as NSString).length
            let given = (field as? ScrubNumberField)?.editBefore ?? (field as? ParamField)?.given
            if editor.string != given { focus.text = editor.string }
            if let soft = field as? SoftField { soft.abandon() } else { field.abortEditing() }
            return focus
        }
        guard responder.isDescendant(of: panel), let key = name(of: responder) else { return nil }
        return PanelFocus(key: key)
    }

    /// Puts the keyboard back on the control that took the old one's place.
    func give(to panel: NSView) {
        guard !key.isEmpty, let view = panel.allSubviews.first(where: { Self.name(of: $0) == key }), let window = panel.window else { return }
        panel.layoutSubtreeIfNeeded()
        window.makeFirstResponder(view)
        guard let field = view as? NSTextField, let editor = field.currentEditor() else { return }
        if let text { editor.string = text }
        let length = (editor.string as NSString).length, start = min(range.location, length)
        editor.selectedRange = whole ? NSRange(location: 0, length: length) : NSRange(location: start, length: min(range.length, length - start))
    }

    /// A slider, its number and its keyframe button go by the same name, so the kind is part of it.
    private static func name(of view: NSView) -> String? {
        guard let id = (view as? ScrubNumberField)?.key ?? view.identifier?.rawValue, !id.isEmpty else { return nil }
        return "\(type(of: view)) \(id)"
    }

    /// The control in `panel` the mouse holds.
    static func held(in panel: NSView) -> (any DragControl)? {
        panel.allSubviews.lazy.compactMap { $0 as? any DragControl }.first(where: \.isHeld)
    }

    /// Lets go of every control that is held, without setting anything. False when there was none.
    static func dropDrags(in panel: NSView) -> Bool {
        let held = panel.allSubviews.compactMap { $0 as? any DragControl }.filter(\.isHeld)
        held.forEach { $0.letGo() }
        return !held.isEmpty
    }

    /// Sets what was let go already and only waits for more, before the panel is about other clips.
    static func settle(in panel: NSView) {
        for v in panel.allSubviews { (v as? any DragControl)?.settleNow() }
    }
}
