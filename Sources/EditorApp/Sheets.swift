import AppKit
import EditorCore
import EditorKit

/// Window-scoped sheets, inline renames, the comment popover and small styled
/// form sheets so no project question ever blocks the rest of the app.
@MainActor
enum Sheets {
    static func host(_ preferred: NSWindow? = nil) -> NSWindow? {
        preferred ?? NSApp.keyWindow ?? (NSApp.delegate as? AppDelegate)?.window?.window
    }

    /// Shows `alert` on a window. Escape presses `keep`, or else Cancel or the only button.
    static func run(_ alert: NSAlert, on window: NSWindow? = nil, about editor: MainWindowController? = nil, keep: NSButton? = nil) async -> NSApplication.ModalResponse {
        guard let w = host(window) else { return .cancel }
        if !w.isVisible { w.makeKeyAndOrderFront(nil) }
        let press = { [weak alert] in
            let all = alert?.buttons ?? []
            (keep ?? all.first { $0.title == "Cancel" } ?? (all.count == 1 ? all[0] : nil))?.performClick(nil)
        }
        return await same(editor) { await escaping(alert.window, press) { await alert.beginSheetModal(for: w) } } ?? .cancel
    }

    /// Runs `cancel` when Escape is pressed in `sheet` while `show` has it up,
    /// wherever the caret is: a text field keeps the key to itself and never
    /// hands it to the Cancel button. While letters are composed it is theirs.
    static func escaping<T>(_ sheet: NSWindow, _ cancel: @escaping () -> Void, _ show: () async -> T) async -> T {
        let number = { [weak sheet] in sheet?.windowNumber }, composing = { [weak sheet] in (sheet?.firstResponder as? NSTextView)?.hasMarkedText() == true }
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            let ours = e.keyCode == 53 && MainActor.assumeIsolated { number() == e.windowNumber && !composing() }
            // Held down it does one thing: Escape that ended something in the sheet does not close it too.
            if ours, !e.isARepeat { MainActor.assumeIsolated { cancel() } }
            return ours ? nil : e
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        return await show()
    }

    /// Waits until the sheet that is on its way out is gone, so that the next one can come.
    static func closed(_ window: NSWindow) async -> Bool {
        for _ in 0..<40 where window.attachedSheet != nil { try? await Task.sleep(for: .milliseconds(50)) }
        return window.attachedSheet == nil
    }

    static func run(_ panel: NSSavePanel, on window: NSWindow? = nil, about editor: MainWindowController? = nil) async -> NSApplication.ModalResponse {
        guard let w = host(window) else { return .cancel }
        if !w.isVisible { w.makeKeyAndOrderFront(nil) }
        return await same(editor) { await panel.beginSheetModal(for: w) } ?? .cancel
    }

    /// The answer to a question about the open project (`about` in the calls
    /// above), or nil when another project is open by then: an agent can
    /// switch while a sheet is up, and the answer was not meant for that one.
    private static func same<T>(_ editor: MainWindowController?, _ ask: () async -> T) async -> T? {
        guard let editor else { return await ask() }
        let asked = await editor.runtime.editor.session
        let answer = await ask()
        guard await editor.runtime.editor.session === asked else {
            editor.show("Another project was opened meanwhile, so nothing was changed")
            return nil
        }
        return answer
    }

    /// Asks before something is lost. Return and Escape both keep it; only a
    /// click on `button` goes on.
    static func sure(_ question: String, _ info: String, _ button: String, on window: NSWindow? = nil, about editor: MainWindowController? = nil) async -> Bool {
        let a = NSAlert()
        a.messageText = question
        a.informativeText = info
        let go = a.addButton(withTitle: button), keep = a.addButton(withTitle: "Cancel")
        go.hasDestructiveAction = true
        go.keyEquivalent = ""
        keep.keyEquivalent = "\r"
        return await run(a, on: window, about: editor) == .alertFirstButtonReturn
    }

    static func name(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    /// Asks for one line of text in a window-scoped sheet.
    static func askText(
        _ question: String,
        info: String = "",
        value: String = "",
        okTitle: String = "OK",
        on window: NSWindow? = nil,
        about editor: MainWindowController? = nil
    ) async -> String? {
        let a = NSAlert()
        a.messageText = question
        a.informativeText = info
        let f = SoftField(frame: NSRect(x: 0, y: 0, width: 320, height: 26))
        f.stringValue = value
        a.accessoryView = f
        a.addButton(withTitle: okTitle)
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = f
        guard await run(a, on: window, about: editor) == .alertFirstButtonReturn else { return nil }
        return f.stringValue
    }
}

// MARK: In-place rename overlay

/// Edits a track, marker or version label right where it sits, and stays
/// over it while the timeline scrolls or zooms. Return or a click elsewhere
/// keeps the new name; Escape cancels.
@MainActor
final class InlineRename: NSObject, NSTextFieldDelegate {
    private static var active: InlineRename?

    /// Where the name is now; nil once it is gone.
    private let place: () -> NSRect?
    let field: SoftField
    private let original: String
    private let onCommit: (String) -> Void
    /// Told what is typed, so a tab can grow with it; at the end, what stays.
    private let onType: ((String) -> Void)?
    private var finished = false

    private init(in view: NSView, place: @escaping () -> NSRect?, value: String, font: NSFont, onType: ((String) -> Void)?, onCommit: @escaping (String) -> Void) {
        self.place = place
        self.onType = onType
        self.original = value
        self.onCommit = onCommit
        self.field = SoftField(frame: place() ?? .zero)
        super.init()
        field.stringValue = value
        field.font = font
        field.setAccessibilityLabel("Rename")
        view.addSubview(field)
        field.selectText(nil)
        field.layer?.backgroundColor = Theme.ground.cgColor
        field.layer?.borderWidth = FocusRing.width
        field.layer?.borderColor = FocusRing.color.cgColor
        field.delegate = self
    }

    @discardableResult
    static func begin(
        in view: NSView,
        place: @escaping () -> NSRect?,
        value: String,
        font: NSFont = Theme.font(12, .medium),
        onType: ((String) -> Void)? = nil,
        onCommit: @escaping (String) -> Void
    ) -> InlineRename {
        active?.cancel()
        let editor = InlineRename(in: view, place: place, value: value, font: font, onType: onType, onCommit: onCommit)
        active = editor
        return editor
    }

    static var current: InlineRename? { active }

    /// Moves it along with its name, or drops it when that is gone.
    func follow() {
        guard let to = place() else { return cancel() }
        if field.frame != to { field.frame = to }
    }

    func setText(_ text: String) {
        if let editor = field.currentEditor() {
            editor.string = text
        } else {
            field.stringValue = text
        }
        typed()
    }

    func controlTextDidChange(_ obj: Notification) { typed() }

    private func typed() {
        guard let onType else { return }
        onType(field.currentEditor()?.string ?? field.stringValue)
        follow()
    }

    func commit() {
        guard !finished else { return }
        finished = true
        let raw = field.currentEditor()?.string ?? field.stringValue
        let next = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        cleanup()
        onType?(next.isEmpty ? original : next)
        if !next.isEmpty, next != original { onCommit(next) }
    }

    func cancel() {
        guard !finished else { return }
        finished = true
        cleanup()
        onType?(original)
    }

    private func cleanup() {
        let window = field.window, typing = field.currentEditor() != nil
        field.delegate = nil
        field.removeFromSuperview()
        if Self.active === self { Self.active = nil }
        if typing { (window as? EditorWindow)?.focusTimeline() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)) {
            commit()
            return true
        }
        if sel == #selector(NSResponder.cancelOperation(_:)) {
            cancel()
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        commit()
    }
}

// MARK: Comment popover at the playhead

/// Small popover anchored to the playhead (or marked range) for adding a comment.
@MainActor
final class CommentPopover: NSViewController, NSTextFieldDelegate, NSPopoverDelegate {
    private static var activePopover: NSPopover?
    private static var activeController: CommentPopover?

    /// What was typed and not sent, by project and moment. A click outside
    /// closes the popover, and people click outside to check the moment.
    private static var drafts: [String: String] = [:]
    /// The draft that was clicked away from: it goes along to the next moment asked about.
    private static var inHand: String?

    private let heading: String, moment: String
    private(set) var dismissed = false
    private let onSubmit: (String) -> Void
    private weak var popover: NSPopover?
    let field = SoftField(frame: .zero)
    private let addButton = SoftButton(title: "Add comment", target: nil, action: nil)

    init(heading: String, moment: String, onSubmit: @escaping (String) -> Void) {
        self.heading = heading
        self.moment = moment
        self.onSubmit = onSubmit
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        // No fill of its own: it would cover the popover's edge, and the
        // edge is what sets it apart from the timeline under it.
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 312, height: 120))

        let title = NSTextField(labelWithString: heading)
        title.font = Theme.digits(12, .medium)
        title.textColor = Theme.quiet

        field.placeholderString = "Write a note for this moment…"
        field.delegate = self
        field.setAccessibilityLabel("Comment")
        if Self.drafts[moment] == nil, let old = Self.inHand { Self.drafts[moment] = Self.drafts.removeValue(forKey: old) }
        Self.inHand = nil
        field.stringValue = Self.drafts[moment] ?? ""

        let cancel = SoftButton(title: "Cancel", target: self, action: #selector(cancelPressed))
        cancel.keyEquivalent = "\u{1B}"
        addButton.look = .main
        addButton.target = self
        addButton.action = #selector(submitPressed)
        addButton.isEnabled = !text.isEmpty

        let buttons = NSStackView(views: [NSView(), cancel, addButton])
        buttons.spacing = 8

        let stack = NSStackView(views: [title, field, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            field.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
            root.widthAnchor.constraint(equalToConstant: 312),
        ])
        view = root
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(field)
        // A draft goes on where it stopped.
        field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
    }

    private var text: String { field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    func controlTextDidChange(_ obj: Notification) {
        addButton.isEnabled = !text.isEmpty
        Self.drafts[moment] = text.isEmpty ? nil : field.stringValue
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)) {
            submitPressed()
            return true
        }
        if sel == #selector(NSResponder.cancelOperation(_:)) {
            cancelPressed()
            return true
        }
        return false
    }

    @objc private func submitPressed() {
        let text = text
        guard !text.isEmpty else { return }
        Self.drafts[moment] = nil
        dismissed = true
        popover?.performClose(nil)
        onSubmit(text)
    }

    @objc private func cancelPressed() {
        dismissed = true
        popover?.close()
    }

    func popoverDidClose(_ notification: Notification) {
        if !dismissed, !text.isEmpty { Self.inHand = moment }
        if Self.activeController === self {
            Self.activeController = nil
            Self.activePopover = nil
        }
    }

    static var isShown: Bool { activePopover?.isShown == true }
    static func closeActive() { activePopover?.performClose(nil) }
    // The field editor can exist before the popover accepts clicks.
    private(set) var didShow = false
    func popoverDidShow(_ notification: Notification) { didShow = true }
    static var current: CommentPopover? { activeController }

    static func show(
        relativeTo rect: NSRect,
        of view: NSView,
        heading: String,
        moment: String,
        onSubmit: @escaping (String) -> Void
    ) {
        activePopover?.performClose(nil)
        let vc = CommentPopover(heading: heading, moment: moment, onSubmit: onSubmit)
        let pop = NSPopover()
        pop.contentViewController = vc
        pop.behavior = .transient
        pop.animates = !Accessibility.reduceMotion
        pop.appearance = NSAppearance(named: .darkAqua)
        pop.delegate = vc
        vc.popover = pop
        activePopover = pop
        activeController = vc
        // Above the ruler (the timeline is flipped), so the clip it is about stays in sight.
        pop.show(relativeTo: rect, of: view, preferredEdge: .minY)
    }
}

// MARK: Styled small form sheets (Save export preset, Other Macs)

/// Base helper for small app-styled sheet forms presented with `window.beginSheet`.
@MainActor
class FormSheetController: NSObject {
    let sheet: NSWindow
    private weak var host: NSWindow?

    init(width: CGFloat) {
        sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 260),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        Theme.dress(sheet)
        sheet.backgroundColor = Theme.pane
        sheet.isReleasedWhenClosed = false
        super.init()
    }

    func header(_ title: String, subtitle: String) -> NSStackView {
        let h = NSTextField(labelWithString: title)
        h.font = Theme.font(15, .semibold)
        h.textColor = Theme.text
        let sub = NSTextField(wrappingLabelWithString: subtitle)
        sub.font = Theme.body
        sub.textColor = Theme.quiet
        let s = NSStackView(views: [h, sub])
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = 4
        return s
    }

    func fieldLabel(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = Theme.font(12, .medium)
        l.textColor = Theme.quiet
        l.alignment = .right
        return l
    }

    func finish(_ response: NSApplication.ModalResponse) {
        host?.endSheet(sheet, returnCode: response)
    }

    func present(on window: NSWindow) async -> NSApplication.ModalResponse {
        host = window
        if !window.isVisible { window.makeKeyAndOrderFront(nil) }
        sheet.contentView?.layoutSubtreeIfNeeded()
        if let fitting = sheet.contentView?.fittingSize {
            sheet.setContentSize(NSSize(width: sheet.frame.width, height: max(180, fitting.height)))
        }
        return await Sheets.escaping(sheet, { [weak self] in self?.finish(.cancel) }) {
            await withCheckedContinuation { cont in
                window.beginSheet(sheet) { response in
                    cont.resume(returning: response)
                }
            }
        }
    }
}

/// File › Export Presets › Save Export Preset… as a small styled form sheet.
@MainActor
final class SaveExportPresetSheet: FormSheetController, NSTextFieldDelegate {
    private let from = SoftPopUp(frame: .zero, pullsDown: false)
    private let name = SoftField(frame: .zero)
    private let width = SoftField(frame: .zero)
    private let height = SoftField(frame: .zero)
    private let fps = SoftField(frame: .zero)
    private let mbps = SoftField(frame: .zero)
    private let saveButton = SoftButton(title: "Save preset", target: nil, action: nil)

    struct Result {
        var name: String
        var from: String
        var width: Int?
        var height: Int?
        var frameRate: Int?
        var videoBitrateMbps: Double?
    }

    private let presets: [String: ExportPreset], canvas: ProjectSettings?

    init(presets: [String: ExportPreset], canvas: ProjectSettings?) {
        (self.presets, self.canvas) = (presets, canvas)
        super.init(width: 420)
        from.fill(presets.keys.sorted())
        from.target = self
        from.action = #selector(picked)
        name.placeholderString = "e.g. YouTube 4K"
        name.delegate = self
        for f in [width, height, fps, mbps] { f.font = Theme.digits(12) }

        let times = NSTextField(labelWithString: "×")
        times.textColor = Theme.quiet
        let sizeRow = NSStackView(views: [width, times, height])
        sizeRow.spacing = 6
        width.widthAnchor.constraint(equalTo: height.widthAnchor).isActive = true

        let grid = NSGridView(views: [
            [fieldLabel("Start from"), from],
            [fieldLabel("Name"), name],
            [fieldLabel("Size"), sizeRow],
            [fieldLabel("Frame rate"), fps],
            [fieldLabel("Video bit rate"), mbps],
        ])
        grid.rowSpacing = 10
        grid.columnSpacing = 12
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 0).width = 96
        grid.column(at: 1).xPlacement = .fill
        grid.rowAlignment = .firstBaseline

        let cancel = SoftButton(title: "Cancel", target: self, action: #selector(cancelled))
        cancel.keyEquivalent = "\u{1B}"
        saveButton.look = .main
        saveButton.target = self
        saveButton.action = #selector(saved)
        saveButton.keyEquivalent = "\r"
        saveButton.isEnabled = false

        let footer = NSStackView(views: [NSView(), cancel, saveButton])
        footer.spacing = 8

        let head = header("Save export preset", subtitle: "Starts from the chosen preset; empty fields keep its values.")
        let stack = NSStackView(views: [head, grid, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 18, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = Theme.pane.cgColor
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            head.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            grid.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
        ])
        sheet.contentView = root
        sheet.initialFirstResponder = name
        picked()
    }

    /// An empty field shows what it keeps.
    @objc private func picked() {
        let p = presets[from.chosen ?? ""]
        width.placeholderString = (p?.width ?? canvas?.width).map(String.init) ?? "As the project"
        height.placeholderString = (p?.height ?? canvas?.height).map(String.init) ?? "As the project"
        fps.placeholderString = (p?.frameRate?.fps ?? canvas?.frameRate.fps).map { "\($0) fps" } ?? "As the project"
        mbps.placeholderString = p?.videoBitrateMbps.map { "\(ControlPanel.number($0)) Mbps" } ?? "Set by the codec"
    }

    func controlTextDidChange(_ obj: Notification) {
        saveButton.isEnabled = !name.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
    }

    @objc private func saved() {
        guard !name.stringValue.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        finish(.OK)
    }

    @objc private func cancelled() { finish(.cancel) }

    static func run(presets: [String: ExportPreset], canvas: ProjectSettings?, on window: NSWindow) async -> Result? {
        let controller = SaveExportPresetSheet(presets: presets, canvas: canvas)
        let response = await controller.present(on: window)
        guard response == .OK else { return nil }
        let trimmed = controller.name.stringValue.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return Result(
            name: trimmed,
            from: controller.from.chosen ?? "",
            width: Int(controller.width.stringValue.trimmingCharacters(in: .whitespaces)),
            height: Int(controller.height.stringValue.trimmingCharacters(in: .whitespaces)),
            frameRate: Int(controller.fps.stringValue.trimmingCharacters(in: .whitespaces)),
            videoBitrateMbps: Double(controller.mbps.stringValue.trimmingCharacters(in: .whitespaces))
        )
    }
}

/// File › Footage › Other Macs… as a small styled form sheet.
@MainActor
final class OtherMacsSheet: FormSheetController, NSTextFieldDelegate {
    private let macs: [String: UserSettings.OtherMac]
    private let which = SoftPopUp(frame: .zero, pullsDown: false)
    private let name = SoftField(frame: .zero)
    private let ssh = SoftField(frame: .zero)
    private let folders = SoftField(frame: .zero)
    private let forgetButton = SoftButton(title: "Forget", target: nil, action: nil)
    private let saveButton = SoftButton(title: "Save and check", target: nil, action: nil)

    enum Outcome {
        case save(old: String?, name: String, ssh: String, folders: [String])
        case forget(String)
    }

    init(macs: [String: UserSettings.OtherMac]) {
        self.macs = macs
        super.init(width: 448)
        let names = macs.keys.sorted()
        which.addItems(withTitles: ["New Mac"] + names)
        which.selectItem(at: names.isEmpty ? 0 : 1)
        which.target = self
        which.action = #selector(picked)

        name.placeholderString = "Studio"
        ssh.placeholderString = "studio or user@studio.local"
        folders.placeholderString = "/Volumes/Footage, /Users/me/Movies"
        name.delegate = self
        ssh.delegate = self

        let grid = NSGridView(views: [
            [fieldLabel("Mac"), which],
            [fieldLabel("Name"), name],
            [fieldLabel("SSH host"), ssh],
            [fieldLabel("Footage in"), folders],
        ])
        grid.rowSpacing = 10
        grid.columnSpacing = 12
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 0).width = 88
        grid.column(at: 1).xPlacement = .fill
        grid.rowAlignment = .firstBaseline

        forgetButton.target = self
        forgetButton.action = #selector(forgot)
        let cancel = SoftButton(title: "Cancel", target: self, action: #selector(cancelled))
        cancel.keyEquivalent = "\u{1B}"
        saveButton.look = .main
        saveButton.target = self
        saveButton.action = #selector(saved)
        saveButton.keyEquivalent = "\r"

        let footer = NSStackView(views: [forgetButton, NSView(), cancel, saveButton])
        footer.spacing = 8

        let head = header(
            "Other Macs",
            subtitle: "A Mac that keeps footage and can export the film. It needs Bombilla, Remote Login and passwordless ssh."
        )
        let stack = NSStackView(views: [head, grid, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 18, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = Theme.pane.cgColor
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            head.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            grid.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
        ])
        sheet.contentView = root
        sheet.initialFirstResponder = name
        picked()
    }

    private var selectedExisting: String? {
        which.indexOfSelectedItem > 0 ? which.titleOfSelectedItem : nil
    }

    @objc private func picked() {
        let existing = selectedExisting
        let m = existing.flatMap { macs[$0] }
        name.stringValue = existing ?? ""
        ssh.stringValue = m?.ssh ?? ""
        folders.stringValue = m?.footage.joined(separator: ", ") ?? ""
        forgetButton.isHidden = existing == nil
        updateEnabled()
    }

    func controlTextDidChange(_ obj: Notification) { updateEnabled() }

    private func updateEnabled() {
        let hasName = !name.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
        let hasSSH = !ssh.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
        saveButton.isEnabled = hasName && hasSSH
    }

    @objc private func saved() {
        guard saveButton.isEnabled else { return }
        finish(.OK)
    }

    @objc private func forgot() { finish(.abort) }
    @objc private func cancelled() { finish(.cancel) }

    static func run(macs: [String: UserSettings.OtherMac], on window: NSWindow) async -> Outcome? {
        let controller = OtherMacsSheet(macs: macs)
        let response = await controller.present(on: window)
        switch response {
        case .abort:
            return controller.selectedExisting.map(Outcome.forget)
        case .OK:
            let newName = controller.name.stringValue.trimmingCharacters(in: .whitespaces)
            let sshHost = controller.ssh.stringValue.trimmingCharacters(in: .whitespaces)
            let list = controller.folders.stringValue
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard !newName.isEmpty, !sshHost.isEmpty else { return nil }
            return .save(old: controller.selectedExisting, name: newName, ssh: sshHost, folders: list)
        default:
            return nil
        }
    }
}

// MARK: Timeline inline renames (kept outside TimelineView.swift)

extension TimelineView {
    func beginInlineRename(of track: Track) {
        let seen = owner?.film
        InlineRename.begin(in: self, place: { [weak self] in
            guard let self, let r = rows.first(where: { $0.track.id == track.id }) else { return nil }
            return nameRect(r).insetBy(dx: -2, dy: -3)
        }, value: track.name) { [weak self] name in
            self?.owner?.start(for: seen) { await self?.owner?.runTool("track.set", .object(["id": .string(track.id.raw), "name": .string(name)])) }
        }
    }

    func beginInlineRename(of marker: Marker) {
        let seen = owner?.film
        InlineRename.begin(in: self, place: { [weak self] in
            guard let self, let m = project?.markers.first(where: { $0.id == marker.id }) else { return nil }
            // At the right edge it slides left to stay whole; it goes under the track names with its marker.
            let width: CGFloat = 150, x = xPosition(m.time) + 1
            return NSRect(x: min(x, max(visibleRect.minX + TimelineView.headerWidth, visibleRect.maxX - width - 6)), y: laneY - 10, width: width, height: 20)
        }, value: marker.name, font: Theme.font(10, .semibold)) { [weak self] name in
            self?.owner?.start(for: seen) { await self?.owner?.runTool("marker.set", .object(["id": .string(marker.id.raw), "name": .string(name)])) }
        }
    }

    /// Scrolling and zooming draw again: the field being typed in moves along.
    override func viewWillDraw() {
        super.viewWillDraw()
        InlineRename.current?.follow()
    }

    /// Anchor rectangle on the timeline ruler for the comment popover at `time`.
    func commentAnchorRect(at time: Time) -> NSRect {
        let rawX = xPosition(time)
        let minX = visibleRect.minX + TimelineView.headerWidth + 8
        let maxX = max(minX, visibleRect.maxX - 8)
        let clampedX = min(max(rawX, minX), maxX)
        return NSRect(x: clampedX - 6, y: rulerTop + 2, width: 12, height: 24)
    }
}

extension NSPopUpButton {
    /// Fills it with saved names as people write them ("Lesson" for "lesson").
    func fill(_ names: [String], choose first: String? = nil) {
        removeAllItems()
        for n in names {
            let i = NSMenuItem(title: n == "youtube" ? "YouTube" : n.capitalizedFirst, action: nil, keyEquivalent: "")
            i.representedObject = n
            menu?.addItem(i)
        }
        if let i = names.firstIndex(of: first ?? "") { selectItem(at: i) }
    }

    /// The saved name behind the chosen item.
    var chosen: String? { selectedItem?.representedObject as? String }
}
