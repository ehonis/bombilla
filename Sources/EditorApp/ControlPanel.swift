import AppKit
import EditorCore
import EditorKit

/// A panel of controls that is built again whenever the project changes. Every
/// control is a tool call, the same an agent makes, and a field someone is
/// typing in survives the building.
@MainActor
class ControlPanel: NSView, HoldsControls {
    weak var owner: MainWindowController?
    let content = NSStackView()
    var project: Project?
    /// Controls, by identifier, for the self-test.
    var controls: [String: NSControl] = [:]
    private var handlers: [ObjectIdentifier: (NSControl) -> Void] = [:]
    var rebuilding = false
    /// What the panel shows, for a field being typed in.
    private var builtFor: [EntityID] = []
    private var builtIn: EntityID?
    private var settling: Timer?
    private var afterDrag: Timer?
    /// Built for an older project or selection while hidden.
    private var stale = false

    /// Fills `content`.
    func build() {}
    /// The object the controls are about: typing goes on only while it is the same.
    var subject: EntityID? { nil }
    /// The same for a panel about several.
    var subjects: [EntityID] { subject.map { [$0] } ?? [] }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.pane.cgColor
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 10
        content.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 16, right: 14)
        let doc = TopDownView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(content)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = doc
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            content.leadingAnchor.constraint(equalTo: doc.leadingAnchor), content.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            content.topAnchor.constraint(equalTo: doc.topAnchor), content.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Adds `view` to `content` stretched cleanly to the panel's inner width (300–420 pt).
    func addFull(_ view: NSView) {
        content.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -28).isActive = true
    }

    /// Builds the panel again, or once it is shown: building every control
    /// takes tens of milliseconds, and with nothing selected this runs each
    /// time the playhead reaches another clip (measured: a scrub across cuts
    /// blocked the window for about 50 ms per clip).
    func refresh() {
        guard window != nil else { stale = true; return }
        stale = false
        rebuild()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // A window made in code works out the order of Tab once, and every
        // control of a panel built after that would have none.
        window?.autorecalculatesKeyViewLoop = true
        if stale, window != nil { stale = false; rebuild() }
    }

    func rebuild() {
        let same = subjects == builtFor && project?.id == builtIn
        // The same clips stay where they were scrolled to, others start at their heading.
        let scroll = content.enclosingScrollView, top = Set(subjects) == Set(builtFor) && project?.id == builtIn ? scroll?.contentView.bounds.minY ?? 0 : 0
        // The control under the mouse stays until it is let go, unless
        // its clip is no longer the one shown: then the drag is given up.
        if same, PanelFocus.held(in: content) != nil { return rebuildAfterDrag() }
        if PanelFocus.dropDrags(in: content) { InspectorEdits.cancelPreview(in: owner) }
        afterDrag?.invalidate()
        afterDrag = nil
        // Someone may be typing in a field while an agent edits: the field
        // that takes its place goes on with the same text. What was typed for
        // another clip goes with that clip's field.
        let focus = PanelFocus.take(from: content)
        rebuilding = true
        content.arrangedSubviews.forEach { $0.removeFromSuperview() }
        controls = [:]
        handlers = [:]
        build()
        rebuilding = false
        builtFor = subjects
        builtIn = project?.id
        if let scroll, let doc = scroll.documentView, top > 0 || scroll.contentView.bounds.minY != 0 {
            doc.layoutSubtreeIfNeeded()
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, min(top, doc.frame.height - scroll.contentView.bounds.height))))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        if same { focus?.give(to: content) }
    }

    func cancelDrags() {
        guard PanelFocus.dropDrags(in: content) else { return }
        InspectorEdits.cancelPreview(in: owner)
        // Not at once: this also runs while AppKit takes the panel out of the window.
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
    }

    private func rebuildAfterDrag() {
        guard afterDrag == nil else { return }
        afterDrag = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] t in
            guard let self else { return t.invalidate() }
            MainActor.assumeIsolated {
                guard PanelFocus.held(in: self.content) == nil else { return }
                self.afterDrag?.invalidate()
                self.afterDrag = nil
                self.refresh()
            }
        }
    }

    /// Sets something. When it is refused the panel shows the stored values again.
    func run(_ tool: String, _ args: [String: JSONValue]) {
        InspectorEdits.commit(tool, args, in: owner) { [weak self] in self?.rebuild() }
    }

    /// A control's value: shown on the picture while it is dragged, set when it is let go.
    func set(_ tool: String, _ args: [String: JSONValue], final: Bool) {
        if final { run(tool, args) } else { InspectorEdits.preview(tool, args, in: owner) }
    }

    // MARK: small views

    /// Names a number field. It has its own way to set its value, `onValueChange`,
    /// so its target and action stay its own.
    func register(_ f: ScrubNumberField, _ key: String, _ change: @escaping (_ value: Double, _ final: Bool) -> Void) {
        f.controlSize = .small
        f.identifier = .init(key)
        f.onValueChange = change
        controls[key] = f
    }

    func register(_ c: NSControl, _ key: String, width: CGFloat? = nil, _ change: @escaping (NSControl) -> Void) {
        assert(!(c is ScrubNumberField), "a number field sets its value through onValueChange")
        c.controlSize = .small
        c.identifier = .init(key)
        c.target = self
        c.action = #selector(changed(_:))
        if let width { c.widthAnchor.constraint(equalToConstant: width).isActive = true }
        controls[key] = c
        handlers[ObjectIdentifier(c)] = change
    }

    @objc private func changed(_ c: NSControl) {
        guard !rebuilding else { return }
        handlers[ObjectIdentifier(c)]?(c)
    }

    func field(_ key: String, _ value: String, width: CGFloat? = nil, _ set: @escaping (String) -> Void) -> ParamField {
        let f = ParamField(string: value)
        f.given = value
        f.cell?.sendsActionOnEndEditing = true
        register(f, key, width: width) { set($0.stringValue) }
        return f
    }

    func popup(_ key: String, _ items: [String], _ value: String?, _ set: @escaping (String) -> Void) -> NSPopUpButton {
        let b = SoftPopUp(frame: .zero, pullsDown: false)
        // addItems would merge two of the same name.
        for i in items { b.menu?.addItem(NSMenuItem(title: i, action: nil, keyEquivalent: "")) }
        if let value { b.selectItem(withTitle: value) }
        register(b, key) { set(($0 as? NSPopUpButton)?.titleOfSelectedItem ?? "") }
        return b
    }

    func action(_ key: String, _ text: String, _ press: @escaping (NSControl) -> Void) -> NSButton {
        let b = SoftButton(title: text, target: nil, action: nil)
        b.bezelStyle = .rounded
        register(b, key, press)
        return b
    }

    static func number(_ v: Double) -> String { v == v.rounded() && abs(v) < 1e9 ? String(Int(v)) : String(format: "%.3f", v).replacing(/0+$/, with: "") }
    static func number(_ s: String) -> Double? { Double(s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")) }

    func settle(_ f: @escaping @MainActor () -> Void) {
        settling?.invalidate()
        settling = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { _ in MainActor.assumeIsolated { f() } }
    }

    func title(_ s: String, _ font: NSFont = Theme.heading) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = font
        l.textColor = Theme.text
        l.lineBreakMode = .byTruncatingMiddle
        return l
    }

    /// Starts a group of controls: its name, with room above it.
    func section(_ s: String) {
        if let last = content.arrangedSubviews.last { content.setCustomSpacing(22, after: last) }
        content.addArrangedSubview(title(s, Theme.section))
    }

    func label(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = Theme.body
        l.textColor = Theme.quiet
        return l
    }

    func note(_ s: String) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.textColor = Theme.quiet
        l.font = Theme.small
        return l
    }

    func fixed(_ v: NSView, _ w: CGFloat) -> NSView {
        v.widthAnchor.constraint(equalToConstant: w).isActive = true
        return v
    }

    /// Buttons side by side, in as many rows as they need in the narrowest panel (300 pt).
    func buttonRows(_ buttons: [NSButton]) -> NSView {
        let rows = NSStackView()
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 6
        var row = NSStackView(), used: CGFloat = .infinity
        for b in buttons {
            let w = b.fittingSize.width
            if used + 6 + w > 272 {
                row = NSStackView()
                row.spacing = 6
                rows.addArrangedSubview(row)
                used = -6
            }
            row.addArrangedSubview(b)
            used += 6 + w
        }
        return rows
    }

    /// A raised box around some controls that belong together.
    static func card(_ inner: NSView, inset: CGFloat = 10) -> NSView {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.backgroundColor = Theme.raised.withAlphaComponent(0.65).cgColor
        box.layer?.cornerRadius = 9
        box.layer?.cornerCurve = .continuous
        inner.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: inset),
            inner.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -inset),
            inner.topAnchor.constraint(equalTo: box.topAnchor, constant: inset),
            inner.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -inset),
        ])
        return box
    }

    func separator() -> NSView {
        let b = NSView()
        b.wantsLayer = true
        b.layer?.backgroundColor = Theme.line.cgColor
        b.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return b
    }

    func card(_ inner: NSView, inset: CGFloat = 10) -> NSView { Self.card(inner, inset: inset) }
}

/// A text field that also tells what is in it while someone types.
class ParamField: SoftField {
    /// What it showed when it was made.
    var given = ""
    var onType: ((String) -> Void)?
    /// What Return adds from it ("comment"); nil where it holds a value.
    var adds: String?
    var reads: (String) -> Bool = { _ in true }
    override var refusesTyped: Bool { currentEditor().map { !reads($0.string) } ?? false }

    override func textDidChange(_ n: Notification) {
        super.textDidChange(n)
        invalidateIntrinsicContentSize()
        onType?(currentEditor()?.string ?? stringValue)
    }
}

/// Lays out top-down inside a scroll view.
final class TopDownView: NSView {
    override var isFlipped: Bool { true }
}
