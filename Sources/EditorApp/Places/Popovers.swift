import AppKit
import EditorCore
import EditorKit

/// What opens from the rail's foot and the project's name.
@MainActor
final class Popup: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private let title: String
    /// Closed by the click that also pressed its button: that click must not open it again.
    private var closed = Date.distantPast
    var isShown: Bool { popover.isShown }
    var window: NSWindow? { popover.contentViewController?.view.window }

    /// AppKit can leave the parent window key while the popover edits text.
    func cancelField() -> Bool {
        guard isShown, let editor = window?.firstResponder as? NSTextView, !editor.hasMarkedText(),
              let field = editor.delegate as? SoftField else { return false }
        field.abandon()
        close()
        return true
    }

    private let make: () -> NSView

    /// `make` is asked each time it opens, for what is true then.
    init(_ title: String, _ make: @escaping () -> NSView) {
        (self.title, self.make) = (title, make)
        super.init()
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.behavior = .transient
        popover.animates = !Accessibility.reduceMotion
        popover.delegate = self
    }

    /// At the whole view, or at the part of it that `part` is.
    func toggle(at v: NSView, _ edge: NSRectEdge, _ part: NSRect? = nil) {
        if popover.isShown { return popover.close() }
        guard Date().timeIntervalSince(closed) > 0.2 else { return }
        open(at: v, edge, part)
    }

    func open(at v: NSView, _ edge: NSRectEdge, _ part: NSRect? = nil) {
        guard v.window != nil, !popover.isShown else { return }
        let c = NSViewController()
        c.view = PopupBack(make())
        popover.contentViewController = c
        popover.show(relativeTo: part ?? v.bounds, of: v, preferredEdge: edge)
        // So a tool can find it for a picture.
        popover.contentViewController?.view.window?.title = title
    }

    /// What it points at has moved in its view.
    func point(at part: NSRect) { if popover.isShown, popover.positioningRect != part { popover.positioningRect = part } }
    func resize(to size: NSSize) { if popover.contentSize != size { popover.contentSize = size } }
    func close() { popover.close() }
    /// Without the fade: until it ends AppKit says the popover is shown, and a
    /// click meant to open it again would only close it.
    func closeAtOnce() {
        let fades = popover.animates
        popover.animates = false
        popover.close()
        popover.animates = fades
    }
    func popoverDidClose(_ n: Notification) { closed = Date() }
}

/// The app's own ground under a popover, its arrow included.
private final class PopupBack: NSView {
    init(_ v: NSView) { super.init(frame: .zero); cover(v) }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let frame = window?.contentView?.superview, !frame.subviews.contains(where: { $0.identifier?.rawValue == "back" }) else { return }
        let back = NSView(frame: frame.bounds)
        back.identifier = .init("back")
        back.wantsLayer = true
        back.layer?.backgroundColor = Theme.raised.cgColor
        back.autoresizingMask = [.width, .height]
        frame.addSubview(back, positioned: .below, relativeTo: window?.contentView)
    }
}

/// A line that divides a popover.
@MainActor private func rule() -> NSView {
    let b = NSView()
    b.wantsLayer = true
    b.layer?.backgroundColor = Theme.controlHover.cgColor
    b.heightAnchor.constraint(equalToConstant: 1).isActive = true
    return b
}

@MainActor private func words(_ s: String, _ font: NSFont = Theme.body, _ color: NSColor = Theme.quiet) -> NSTextField {
    let l = NSTextField(wrappingLabelWithString: s)
    (l.font, l.textColor, l.isSelectable) = (font, color, false)
    return l
}

/// A row of a popover that does something: its name from edge to edge.
final class MenuRow: NSButton, Hovering {
    var hovered = false { didSet { needsDisplay = true } }
    private let press: () -> Void

    init(_ title: String, _ symbol: String? = nil, _ press: @escaping () -> Void) {
        self.press = press
        super.init(frame: .zero)
        self.title = title
        image = symbol.flatMap { Theme.symbol($0, 13, .regular) }
        isBordered = false
        target = self
        action = #selector(pressed)
        heightAnchor.constraint(equalToConstant: 28).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func pressed() { press() }
    override var wantsUpdateLayer: Bool { false }
    override var isFlipped: Bool { true }
    override var alignmentRectInsets: NSEdgeInsets { .init() }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: Theme.controlRadius, yRadius: Theme.controlRadius).fill() }
    override func updateTrackingAreas() { super.updateTrackingAreas(); trackHover() }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }

    override func draw(_ dirty: NSRect) {
        if hovered, isEnabled {
            Theme.control.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: Theme.controlRadius, yRadius: Theme.controlRadius).fill()
        }
        var x: CGFloat = 8
        if let image {
            let i = NSImage(size: image.size, flipped: false) { b in image.draw(in: b); Theme.quiet.set(); b.fill(using: .sourceAtop); return true }
            i.draw(in: NSRect(x: x + (16 - i.size.width) / 2, y: ((bounds.height - i.size.height) / 2).rounded(), width: i.size.width, height: i.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            x += 24
        }
        let s = NSAttributedString(string: title, attributes: [.font: Theme.body, .foregroundColor: isEnabled ? Theme.text : Theme.faint]), h = s.size().height
        s.draw(with: NSRect(x: x, y: ((bounds.height - h) / 2).rounded(), width: bounds.width - x - 8, height: h), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

/// Makes a popover's column: every row as wide as it.
@MainActor private func column(_ views: [NSView], width: CGFloat, spacing: CGFloat = 8) -> NSStackView {
    let s = NSStackView(views: views)
    s.orientation = .vertical
    s.alignment = .leading
    s.spacing = spacing
    s.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
    s.widthAnchor.constraint(equalToConstant: width).isActive = true
    for v in views { v.widthAnchor.constraint(equalTo: s.widthAnchor, constant: -28).isActive = true }
    return s
}

/// The project: its name, the picture it makes, and its file.
@MainActor
final class ProjectPanel: NSView, NSTextFieldDelegate {
    private unowned let owner: MainWindowController
    private let done: () -> Void
    let name = SoftField(string: ""), across = SoftField(string: ""), down = SoftField(string: ""), rate = SoftPopUp(frame: .zero, pullsDown: false)
    let hdr = Toggle(checkboxWithTitle: "HDR", target: nil, action: nil)

    init(_ owner: MainWindowController, done: @escaping () -> Void) {
        (self.owner, self.done) = (owner, done)
        super.init(frame: .zero)
        let app = NSApp.delegate as? AppDelegate
        var rows: [NSView] = []
        if let p = owner.project {
            name.font = Theme.font(13, .medium)
            name.setAccessibilityLabel("Name")
            for f in [across, down] { f.alignment = .center; f.font = Theme.digits(12); f.widthAnchor.constraint(equalToConstant: 62).isActive = true }
            across.setAccessibilityLabel("Canvas width")
            down.setAccessibilityLabel("Canvas height")
            // Whole frames only: that is what the project can keep.
            var rates = [24, 25, 30, 48, 50, 60, 120]
            if !rates.contains(p.settings.frameRate.fps) { rates.append(p.settings.frameRate.fps); rates.sort() }
            for r in rates { rate.addItem(withTitle: "\(r) fps") }
            let empty = p.tracks.allSatisfy(\.clips.isEmpty)
            rate.isEnabled = empty
            rate.toolTip = empty ? "Frames a second" : "Settled by the first clip. It can change while the timeline is empty"
            hdr.toolTip = "Keep the brightness of HDR footage (HLG)"
            for c in [name, across, down] as [NSTextField] { c.delegate = self; c.target = self; c.action = #selector(changed(_:)); c.cell?.sendsActionOnEndEditing = true }
            for c in [rate, hdr] as [NSControl] { c.target = self; c.action = #selector(changed(_:)) }
            fill(p)
            func row(_ s: String, _ v: [NSView]) -> NSView {
                let l = words(s)
                l.widthAnchor.constraint(equalToConstant: 76).isActive = true
                let r = NSStackView(views: [l] + v + [NSView()])
                r.spacing = 6
                return r
            }
            rows = [name, row("Canvas", [across, words("×"), down]), row("Frame rate", [rate]), row("Color", [hdr]), rule()]
        }
        func act(_ t: String, _ symbol: String, _ f: @escaping () -> Void) -> MenuRow { MenuRow(t, symbol) { done(); f() } }
        rows += [act("New project…", "plus.square") { app?.newProject(nil) }, act("Open…", "folder") { app?.openProject(nil) }]
        let here = owner.window?.representedURL?.path
        let recent = owner.runtime.editor.settings.current.recentProjects.filter { $0 != here && FileManager.default.fileExists(atPath: $0) }.prefix(5)
        if !recent.isEmpty {
            rows.append(words("Open recent", Theme.small))
            for path in recent {
                let r = act(((path as NSString).lastPathComponent as NSString).deletingPathExtension, "clock") { [weak owner] in Task { await owner?.runTool("project.open", .object(["path": .string(path)])) } }
                r.toolTip = path
                rows.append(r)
            }
        }
        if owner.project != nil {
            rows += [rule(), act("Reveal in Finder", "magnifyingglass") { [weak owner] in
                if let u = owner?.window?.representedURL { NSWorkspace.shared.activateFileViewerSelecting([u]) }
            }, act("Close project", "xmark") { app?.closeProject(nil) }]
        }
        let all = column(rows, width: 320, spacing: 4)
        for v in rows where !(v is MenuRow) { all.setCustomSpacing(8, after: v) }
        cover(all)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// What each field said when it was last filled in: only one that says something else was changed here.
    private var said: [ObjectIdentifier: String] = [:]
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(NSResponder.cancelOperation(_:)), !textView.hasMarkedText() else { return false }
        (control as? SoftField)?.abandon()
        done()
        return true
    }

    private var fields: [(NSControl, key: String)] { [(name, "name"), (across, "width"), (down, "height"), (rate, "frameRate"), (hdr, "dynamicRange")] }
    private func says(_ c: NSControl) -> String { c === rate ? rate.titleOfSelectedItem ?? "" : c === hdr ? (hdr.state == .on ? "hlg" : "sdr") : c.stringValue.trimmingCharacters(in: .whitespaces) }

    /// Sends the one thing the person changed. What an agent changed meanwhile is not in it.
    @objc private func changed(_ sender: NSControl) {
        guard owner.project != nil, let key = fields.first(where: { $0.0 === sender })?.key else { return }
        let new = says(sender)
        guard new != said[ObjectIdentifier(sender)] else { return }
        let value: JSONValue? = switch key {
        case "name": new.isEmpty ? nil : .string(new)
        case "dynamicRange": .string(new)
        default: Int(new.split(separator: " ").first ?? "").flatMap { $0 > 0 ? .number(Double($0)) : nil }
        }
        Task {
            if let value { await owner.runTool("project.setSettings", .object([key: value])) }
            // What the project did not take shows as it is again.
            if let p = await owner.currentProject() { fill(p) }
        }
    }

    private func fill(_ p: Project) {
        // A field that is being typed in is left alone.
        for (f, now) in [(name, p.name), (across, String(p.settings.width)), (down, String(p.settings.height))] where f.currentEditor() == nil { f.stringValue = now }
        rate.selectItem(withTitle: "\(p.settings.frameRate.fps) fps")
        hdr.state = p.settings.dynamicRange == .sdr ? .off : .on
        for (c, _) in fields { said[ObjectIdentifier(c)] = says(c) }
    }
}

/// The agent: what it does now, and how to connect one.
@MainActor
final class AgentPanel: NSView {
    init(_ owner: MainWindowController, state: AgentState, done: @escaping () -> Void) {
        super.init(frame: .zero)
        let app = NSApp.delegate as? AppDelegate
        var rows: [NSView] = []
        switch state {
        case .none:
            rows = [words("No agent connected", Theme.heading, Theme.text), words("An agent such as Claude edits this project beside you, and you can take back all it did in one go. Give it the address below.")]
        case .connected, .working: rows = [words(state.says, Theme.heading, Theme.text)]
        case .blocked(let why): rows = [words("Agents cannot connect", Theme.heading, Theme.wrong), words(why.replacingOccurrences(of: "Agents cannot connect: ", with: "").capitalizedFirst)]
        }
        if let run = owner.agentRun {
            let undo = MenuRow("Undo all of it", "arrow.uturn.backward") { done(); Task { await owner.runTool("history.undo", .object(["whole": .bool(true)])) } }
            let show = MenuRow("Show its clips", "scope") { done(); owner.go(to: .edit); owner.timeline.reveal(run.clips) }
            show.isEnabled = !run.clips.isEmpty
            rows += [words(AgentPill.describe(run), Theme.body, Theme.agent), undo, show]
        }
        rows += [rule(), MenuRow("Copy MCP address", "link") { done(); app?.copyConnection(nil) }, MenuRow("Agent guide", "book") { done(); app?.openAgentGuide(nil) }]
        let all = column(rows, width: 300, spacing: 4)
        for v in rows where !(v is MenuRow) { all.setCustomSpacing(8, after: v) }
        cover(all)
    }

    required init?(coder: NSCoder) { fatalError() }
}
