import AppKit
import EditorKit

extension AppDelegate {
    @objc func showPalette(_ sender: Any?) { window.togglePalette() }
}

extension MainWindowController {
    func togglePalette() {
        if let palette { palette.dismiss(); return }
        guard window?.attachedSheet == nil, fullPicture == nil, let content = window?.contentView else { return }
        shuttle.cancel()
        // Read the editor's menu before the search field owns Copy and Undo.
        guard window?.makeFirstResponder(nil) == true else { return }
        let choices = paletteChoices()
        let view = Palette(self)
        palette = view
        content.cover(view)
        window?.makeFirstResponder(view.field)
        view.show(choices)
    }
}

/// A view over this window. Clicking outside closes it and the search
/// field keeps typing, including the single-letter editing shortcuts.
@MainActor
final class Palette: NSView, NSTextFieldDelegate {
    private weak var owner: MainWindowController?
    private let body = NSView()
    private let icon = NSImageView(image: Theme.symbol("magnifyingglass", 18)!)
    let field = NSTextField()
    private let tip = NSTextField(labelWithString: "")
    private let empty = NSTextField(labelWithString: "No matches. Try a command, clip or marker name.")
    private let rows = (0..<7).map { _ in PaletteRow() }
    private var choices: [Choice] = []
    var ready: Bool { !choices.isEmpty }
    private(set) var matches: [Choice] = []
    private(set) var selected = 0, first = 0
    override var isFlipped: Bool { true }

    init(_ owner: MainWindowController) {
        self.owner = owner
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.44).cgColor
        body.wantsLayer = true
        body.layer?.backgroundColor = Theme.pane.cgColor
        body.layer?.cornerRadius = Theme.cardRadius
        body.layer?.borderWidth = 1
        body.layer?.borderColor = (Accessibility.increaseContrast ? Accessibility.hairline : Theme.controlHover).cgColor
        addSubview(body)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Theme.font(18)
        field.textColor = Theme.text
        field.placeholderString = "Find a command, clip, marker or film"
        field.setAccessibilityLabel("Command palette")
        field.cell?.isScrollable = true
        field.delegate = self
        icon.contentTintColor = Theme.quiet
        for v in [icon, field, tip, empty] as [NSView] { body.addSubview(v) }
        tip.font = Theme.font(12)
        tip.textColor = Theme.quiet
        empty.font = Theme.font(14)
        empty.textColor = Theme.quiet
        for (i, row) in rows.enumerated() {
            row.tag = i
            row.target = self
            row.action = #selector(clicked(_:))
            body.addSubview(row)
        }
        icon.frame = NSRect(x: 20, y: 0, width: 22, height: 26)
        empty.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func take(_ key: String, event: NSEvent) -> Bool {
        if MainWindowController.appShortcuts.contains(key) { return false }
        if key == "cmd+k" {
            if !event.isARepeat { dismiss() }
            return true
        }
        guard let editor = field.currentEditor() as? NSTextView else {
            if key == "escape" { dismiss() }
            return true
        }
        if event.keyCode == 48 && !editor.hasMarkedText() { return true }
        // Send editing chords straight to this field. Even with no selection
        // or nothing to undo, the project must not get a turn.
        switch key {
        case "cmd+a": editor.selectAll(nil)
        case "cmd+c": editor.copy(nil)
        case "cmd+v": editor.paste(nil)
        case "cmd+x": editor.cut(nil)
        case "cmd+delete", "cmd+forwarddelete", "ctrl+a", "ctrl+e": editor.interpretKeyEvents([event])
        default:
            if event.modifierFlags.contains(.control) { return true }
            // Leave typing, including Option dead keys, to the input method.
            guard event.modifierFlags.contains(.command) else { return false }
            if (123...126).contains(event.keyCode) { editor.interpretKeyEvents([event]) }
        }
        return true
    }

    func show(_ choices: [Choice]) {
        self.choices = choices
        filter()
    }

    override func layout() {
        super.layout()
        let width: CGFloat = 586
        let height: CGFloat = matches.isEmpty ? 158 : 107 + CGFloat(min(matches.count, rows.count)) * 44
        body.frame = NSRect(x: (bounds.midX - width / 2).rounded(), y: ((bounds.height - 415) * 0.32).rounded(), width: width, height: height)
        icon.setFrameOrigin(NSPoint(x: 20, y: height - 43))
        field.frame = NSRect(x: 54, y: height - 43, width: width - 78, height: 26)
        tip.frame = NSRect(x: 22, y: 12, width: width - 44, height: 18)
        empty.frame = NSRect(x: 22, y: 68, width: width - 44, height: 22)
        for (i, row) in rows.enumerated() {
            row.frame = NSRect(x: 8, y: height - 60 - CGFloat(i + 1) * 44, width: width - 16, height: 44)
        }
    }

    func controlTextDidChange(_ obj: Notification) { filter() }

    /// The session may finish an edit after the search field has taken
    /// the keyboard. Asking the menus now would give us the field's Undo.
    func refreshHistory() {
        guard let owner else { return }
        let current = matches.indices.contains(selected) ? matches[selected] : nil
        var changed = false, announce = false
        for row in choices {
            let title: String, why: String?
            switch row.tool {
            case "history.undo":
                title = owner.undoMenuTitle
                why = owner.canUndo ? nil : "Nothing to undo"
            case "history.redo":
                title = owner.redoMenuTitle
                why = owner.canRedo ? nil : "Nothing to redo"
            default: continue
            }
            guard row.title != title || row.why != why else { continue }
            (row.title, row.why) = (title, why)
            changed = true
            if row === current { announce = true }
        }
        if changed { filter(keeping: current, announce: announce, refresh: true) }
    }

    private func filter(keeping choice: Choice? = nil, announce: Bool = true, refresh: Bool = false) {
        let words = field.stringValue.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        if words.isEmpty {
            let recent = owner?.paletteHistory ?? []
            matches = choices.sorted { a, b in
                func rank(_ c: Choice) -> Int {
                    if let i = recent.firstIndex(of: c.title) { return i }
                    return c.why != nil ? 30 : c.group == "Playback" ? 10 : c.group == "View" ? 11 : 12
                }
                return rank(a) < rank(b)
            }
        } else {
            matches = choices.compactMap { c in c.rank(words).map { ($0, c) } }.sorted { $0.0 < $1.0 }.map(\.1)
        }
        if let choice, let index = matches.firstIndex(where: { $0 === choice }) {
            selected = index
        } else {
            first = 0
            // After a background edit Return must never run a replacement.
            selected = refresh ? -1 : 0
        }
        let current = matches.indices.contains(selected) ? matches[selected] : nil
        displayRows(announce: announce || current !== choice)
        needsLayout = true
    }

    private func displayRows(announce: Bool = true) {
        empty.isHidden = !matches.isEmpty
        first = max(0, max(selected - rows.count + 1, min(first, selected)))
        for (i, row) in rows.enumerated() {
            let index = first + i
            row.isHidden = !matches.indices.contains(index)
            if !row.isHidden { row.show(matches[index], index == selected) }
        }
        let count = selected < 0 ? "↑↓ Choose     " : matches.count > 1 ? "\(selected + 1) of \(matches.count)     ↑↓ Choose     " : ""
        let run = matches.indices.contains(selected) && matches[selected].why == nil ? "↩ Run     " : ""
        tip.stringValue = count + run + "Esc Close"
        guard announce else { return }
        if matches.indices.contains(selected) {
            let match = matches[selected]
            Accessibility.announce([match.title, match.why ?? match.group, match.key].joined(separator: " "), in: window)
        } else {
            Accessibility.announce(matches.isEmpty ? empty.stringValue : "Choose a command", in: window)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.insertNewline(_:)): run()
        case #selector(NSResponder.cancelOperation(_:)): dismiss()
        default: return false
        }
        return true
    }

    private func move(_ by: Int) {
        selected = max(0, min(matches.count - 1, selected + by))
        displayRows()
    }

    override func scrollWheel(with e: NSEvent) {
        if e.scrollingDeltaY != 0 { move(e.scrollingDeltaY < 0 ? 1 : -1) }
    }

    @objc private func clicked(_ row: PaletteRow) {
        guard let choice = row.clickedChoice, let i = matches.firstIndex(where: { $0 === choice }) else { return }
        selected = i
        run()
    }

    private func run() {
        guard let owner, matches.indices.contains(selected), owner.window?.attachedSheet == nil else { return }
        let choice = matches[selected]
        guard choice.why == nil else { displayRows(); window?.makeFirstResponder(field); return }
        owner.paletteHistory.removeAll { $0 == choice.title }
        owner.paletteHistory = Array(([choice.title] + owner.paletteHistory).prefix(6))
        dismiss()
        choice.run()
    }

    override func mouseDown(with event: NSEvent) {
        if !body.frame.contains(convert(event.locationInWindow, from: nil)) { dismiss() }
    }

    func dismiss() {
        window?.makeFirstResponder(nil)
        removeFromSuperview()
        owner?.palette = nil
    }
}
