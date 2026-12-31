import AppKit
import EditorCore
import EditorKit

/// A panel of controls that is built again whenever the project changes. Every
/// control is a tool call, the same an agent makes, and a field someone is
/// typing in survives the building.
@MainActor
class ControlPanel: NSView {
    weak var owner: MainWindowController?
    let content = NSStackView()
    var project: Project?
    /// Controls, by identifier, for the self-test.
    var controls: [String: NSControl] = [:]
    private var handlers: [ObjectIdentifier: (NSControl) -> Void] = [:]
    var rebuilding = false
    /// What the panel shows, for a field being typed in.
    private var builtFor: EntityID?
    private var settling: Timer?
    /// Built for an older project or selection while hidden.
    private var stale = false

    /// Fills `content`.
    func build() {}
    /// The object the controls are about: typing goes on only while it is the same.
    var subject: EntityID? { nil }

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
        if stale, window != nil { stale = false; rebuild() }
    }

    func rebuild() {
        // Someone may be typing in a field while an agent edits: the field
        // that takes its place goes on with the same text.
        let typing = typed()
        rebuilding = true
        defer { rebuilding = false; goOnTyping(typing) }
        content.arrangedSubviews.forEach { $0.removeFromSuperview() }
        controls = [:]
        handlers = [:]
        build()
    }

    func run(_ tool: String, _ args: [String: JSONValue]) {
        Task { await owner?.runTool(tool, .object(args)) }
    }

    // MARK: small views

    func register(_ c: NSControl, _ key: String, width: CGFloat? = nil, _ change: @escaping (NSControl) -> Void) {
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

    func title(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = Theme.heading
        l.textColor = Theme.text
        l.lineBreakMode = .byTruncatingMiddle
        return l
    }

    /// Starts a group of controls: its name, with room above it.
    func section(_ s: String) {
        if let last = content.arrangedSubviews.last { content.setCustomSpacing(22, after: last) }
        content.addArrangedSubview(title(s))
    }

    /// A slider's row: name, slider, and its value, which can be typed.
    func slide(_ name: String, _ s: NSSlider, _ v: ValueField, _ read: @escaping (String) -> Double? = ValueField.number) -> NSView {
        s.setContentHuggingPriority(.defaultLow, for: .horizontal)
        v.follow(s, read)
        if let key = s.identifier?.rawValue {
            v.identifier = .init(key + ".value")
            controls[key + ".value"] = v
        }
        let row = NSStackView(views: [fixed(label(name), Theme.rowName), s, v])
        row.spacing = 8
        return row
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

    func card(_ inner: NSView, inset: CGFloat = 10) -> NSView {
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

    // MARK: a field that outlives the panel being built again

    struct Typing {
        var key: String, subject: EntityID?, range: NSRange
        /// Set when something was typed: a field that is only in focus shows
        /// what an agent or an undo just made of its value.
        var text: String?
    }

    func typed() -> Typing? {
        guard let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor, let f = editor.delegate as? NSControl,
              let key = f.identifier?.rawValue, controls[key] === f else { return nil }
        let typed = (f as? ParamField).map { $0.given != editor.string } ?? true
        return Typing(key: key, subject: builtFor, range: editor.selectedRange(), text: typed ? editor.string : nil)
    }

    func goOnTyping(_ t: Typing?) {
        builtFor = subject
        guard let t, t.subject == builtFor, let f = controls[t.key] as? NSTextField else { return }
        window?.makeFirstResponder(f)
        guard let editor = f.currentEditor() else { return }
        if let text = t.text { editor.string = text }
        let length = (editor.string as NSString).length, start = min(t.range.location, length)
        editor.selectedRange = NSRange(location: start, length: min(t.range.length, length - start))
    }
}

/// A text field that also tells what is in it while someone types.
class ParamField: SoftField {
    /// What it showed when it was made.
    var given = ""
    var onType: ((String) -> Void)?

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
