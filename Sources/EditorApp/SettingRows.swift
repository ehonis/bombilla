import AppKit
import EditorCore
import EditorKit

/// One setting: its name, the control its kind asks for, and under them why a
/// value was refused.
@MainActor
final class SettingRow: NSView, NSTextFieldDelegate {
    let path: String, kind: SettingKind
    private(set) var control: NSControl
    private let name = NSTextField(labelWithString: "")
    private let why = NSTextField(labelWithString: "")
    private let preview = NSTextField(labelWithString: "")
    private var height: NSLayoutConstraint!
    private(set) var value: JSONValue = .null
    /// Saves a value, and says what was wrong with it.
    private let save: (JSONValue) -> String?
    /// Asks for the JSON of a list in a sheet.
    private let edit: (SettingRow) -> Void
    /// Told why a value was refused, and nil when that is over.
    var onRefusal: ((String?) -> Void)?
    /// What its text field showed when nobody had typed in it.
    private var given = ""

    static let line: CGFloat = 32

    /// Why the last value was not taken, as it stands in the row.
    private(set) var refusal: String?

    init(path: String, name said: SettingName, kind: SettingKind, advanced: Bool, save: @escaping (JSONValue) -> String?, edit: @escaping (SettingRow) -> Void) {
        (self.path, self.kind, self.save, self.edit) = (path, kind, save, edit)
        switch kind {
        case .flag: control = Toggle(checkboxWithTitle: "", target: nil, action: nil)
        case .choice: control = SoftPopUp(frame: .zero, pullsDown: false)
        case .number(let rule, let step):
            let unit = said.unit.isEmpty ? "" : " " + said.unit, r = rule.range
            // A drag and the arrows stop just above a low end that does not count itself.
            let field = ScrubNumberField(range: rule.above ? r.lowerBound + step / 10...r.upperBound : r, step: step, width: 90)
            // Whole numbers go by whole numbers, also slowly.
            if rule.whole { field.fineStep = step }
            field.shy = false
            field.ink = Theme.text
            field.formatValue = { SettingsWindow.text(.number($0)).replacingOccurrences(of: "-", with: "−") + unit }
            control = field
        case .text: control = SoftField(frame: .zero)
        case .json: control = SoftButton(title: "Change…", target: nil, action: nil)
        }
        super.init(frame: .zero)
        let words = NSMutableAttributedString(string: said.label, attributes: [.font: Theme.body, .foregroundColor: Theme.text])
        if advanced { words.append(NSAttributedString(string: "   " + path, attributes: [.font: Theme.small, .foregroundColor: Theme.quiet])) }
        name.attributedStringValue = words
        name.lineBreakMode = .byTruncatingTail
        name.toolTip = path
        why.font = Theme.small
        why.textColor = Theme.wrong
        why.lineBreakMode = .byTruncatingTail
        why.isHidden = true
        preview.font = Theme.small
        preview.textColor = Theme.quiet
        preview.alignment = .right
        preview.lineBreakMode = .byTruncatingTail
        preview.isHidden = kind != .json
        control.setAccessibilityLabel("\(said.label), \(said.group)")
        height = heightAnchor.constraint(equalToConstant: Self.line)
        for v in [name, preview, control, why] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        preview.setContentCompressionResistancePriority(.init(200), for: .horizontal)
        preview.setContentHuggingPriority(.init(200), for: .horizontal)
        NSLayoutConstraint.activate([
            height,
            name.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            name.centerYAnchor.constraint(equalTo: topAnchor, constant: Self.line / 2),
            preview.leadingAnchor.constraint(greaterThanOrEqualTo: name.trailingAnchor, constant: 12),
            preview.trailingAnchor.constraint(equalTo: control.leadingAnchor, constant: -10),
            preview.centerYAnchor.constraint(equalTo: name.centerYAnchor),
            control.leadingAnchor.constraint(greaterThanOrEqualTo: name.trailingAnchor, constant: 12),
            // A text field's own edge is a little inside what it draws.
            control.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14 - control.alignmentRectInsets.right),
            control.centerYAnchor.constraint(equalTo: name.centerYAnchor),
            why.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14 + why.alignmentRectInsets.right),
            why.leadingAnchor.constraint(greaterThanOrEqualTo: name.leadingAnchor),
            why.topAnchor.constraint(equalTo: topAnchor, constant: Self.line - 1),
        ])
        connect()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func connect() {
        switch control {
        case let field as ScrubNumberField:
            field.parseValue = { [weak self] s in
                let n = ValueField.number(s)
                if n == nil { self?.refuse("Must be a number") }
                return n
            }
            field.onValueChange = { [weak self] v, final in if final { self?.set(.number(v)) } }
        case let field as SoftField:
            field.target = self
            field.action = #selector(typed)
            field.cell?.sendsActionOnEndEditing = true
            field.delegate = self
            let wide = field.widthAnchor.constraint(equalToConstant: 260)
            wide.priority = .init(700)
            wide.isActive = true
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true
        case let menu as SoftPopUp:
            if case .choice(let all) = kind { fill(menu, all) }
            menu.target = self
            menu.action = #selector(picked)
        case let toggle as Toggle:
            toggle.target = self
            toggle.action = #selector(flipped)
        default:
            control.target = self
            control.action = #selector(change)
        }
    }

    private func fill(_ menu: SoftPopUp, _ all: [String]) {
        for raw in all {
            menu.addItem(withTitle: SettingName.choice(raw))
            menu.lastItem?.representedObject = raw
        }
    }

    /// Shows a stored value. What someone is typing right now stays, and so does a number under the mouse.
    func show(_ v: JSONValue) {
        // What was refused is no longer about the value that stands here.
        if value != .null, v != value { refuse(nil) }
        value = v
        switch control {
        case let field as ScrubNumberField: if !field.isHeld, let n = v.doubleValue, n != field.value { field.value = n }
        case let field as SoftField:
            let text = v.stringValue ?? ""
            if let editor = field.currentEditor() {
                // In focus with nothing typed yet it goes along.
                guard editor.string == given, text != given else { return }
                editor.string = text
            } else {
                field.stringValue = text
            }
            given = text
        case let menu as SoftPopUp:
            let raw = v.stringValue ?? ""
            // A hand-edited file can hold a word that is none of the choices.
            if menu.indexOfItem(withRepresentedObject: raw) < 0 { fill(menu, [raw]) }
            menu.selectItem(at: menu.indexOfItem(withRepresentedObject: raw))
        case let toggle as Toggle: toggle.state = v.boolValue == true ? .on : .off
        default:
            if case .array(let all) = v, all.allSatisfy({ $0.stringValue != nil }) {
                preview.stringValue = all.isEmpty ? "None" : all.map(SettingsWindow.text).joined(separator: ", ")
            } else {
                preview.stringValue = SettingsWindow.text(v)
            }
            preview.toolTip = preview.stringValue
        }
    }

    /// `again`: it was said before, and the row was only drawn anew.
    func refuse(_ text: String?, again: Bool = false) {
        guard text != refusal else { return }
        refusal = text
        if !again { onRefusal?(text) }
        why.stringValue = text?.replacingOccurrences(of: "-", with: "−") ?? ""
        why.toolTip = text
        why.isHidden = text == nil
        height.constant = Self.line + (text == nil ? 0 : 18)
        if let text, !again {
            NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }

    func set(_ new: JSONValue) {
        let no = kind.refusal(new) ?? save(new)
        refuse(no)
        // What is stored counts, also in a field that was just typed in.
        if no != nil { show(value) }
    }

    @objc private func flipped() { set(.bool((control as? Toggle)?.state == .on)) }
    @objc private func picked() { if let raw = (control as? SoftPopUp)?.selectedItem?.representedObject as? String { set(.string(raw)) } }
    @objc private func change() { edit(self) }
    @objc private func typed() {
        let text = control.stringValue
        // Nothing typed writes nothing: an agent may have set another one meanwhile.
        if text == given || text == value.stringValue { show(value) } else { set(.string(text)) }
    }

    /// Esc puts the old value back.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(NSResponder.cancelOperation(_:)), let field = control as? SoftField else { return false }
        field.abandon()
        show(value)
        window?.makeFirstResponder(nil)
        return true
    }

    var json: String { SettingsWindow.text(value) }
}

/// The settings in groups, each a heading and its rows on a pane.
@MainActor
final class SettingList: NSView {
    private(set) var rows: [SettingRow] = []
    private(set) var headings: [NSTextField] = []
    private let stack = NSStackView()

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        cover(stack, insets: .init(top: 2, left: 0, bottom: 14, right: 0))
    }

    required init?(coder: NSCoder) { fatalError() }

    func fill(_ groups: [(title: String, rows: [SettingRow])]) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        rows = groups.flatMap(\.rows)
        headings = []
        for (i, group) in groups.enumerated() {
            let heading = NSTextField(labelWithString: group.title)
            heading.font = Theme.heading
            heading.textColor = Theme.text
            heading.setAccessibilityRole(NSAccessibility.Role(rawValue: "AXHeading"))
            heading.setAccessibilityLabel(group.title)
            headings.append(heading)
            let card = Pane()
            card.layer?.cornerRadius = Theme.cardRadius
            let lines = NSStackView()
            lines.orientation = .vertical
            lines.spacing = 0
            for (n, row) in group.rows.enumerated() {
                if n > 0 {
                    let rule = NSView()
                    rule.wantsLayer = true
                    rule.layer?.backgroundColor = Theme.line.cgColor
                    lines.addArrangedSubview(rule)
                    rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
                    rule.widthAnchor.constraint(equalTo: lines.widthAnchor, constant: -28).isActive = true
                }
                lines.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: lines.widthAnchor).isActive = true
            }
            card.fill(lines)
            let title = NSView()
            title.cover(heading, insets: .init(top: i == 0 ? 6 : 20, left: 14, bottom: 8, right: 14))
            stack.addArrangedSubview(title)
            stack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }
}
