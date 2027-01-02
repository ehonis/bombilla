import AppKit
import EditorKit

/// Views that keep the keyboard after a click: text, lists, the timeline and
/// the picture. A click on anything else leaves it with the timeline, so
/// Space plays and the arrows step after a look or a tab was clicked.
@MainActor protocol KeepsKeysAfterClick {}
extension NSText: KeepsKeysAfterClick {}
extension NSTextField: KeepsKeysAfterClick {}
extension NSTableView: KeepsKeysAfterClick {}
extension FootageGrid: KeepsKeysAfterClick {}
extension PlanBoard: KeepsKeysAfterClick {}
extension TimelineView: KeepsKeysAfterClick {}
extension PictureOverlay: KeepsKeysAfterClick {}

/// The editor's window. It decides who has the keyboard after a click, and
/// sends ⌘Z to the text being typed or to the project: `NSWindow` answers
/// `undo:` before its controller does, so it has to be routed here.
@MainActor
final class EditorWindow: NSWindow {
    fileprivate var buttonKey: UInt16?
    private var clicking = false
    private weak var focusedCurve: CurveEditor?
    private var editor: MainWindowController? { windowController as? MainWindowController }

    /// Someone is typing. Text that can only be selected does not count.
    var typing: Bool { (firstResponder as? NSText)?.isEditable == true }

    /// Gives the keyboard back to the timeline; text being typed is kept.
    @discardableResult
    func focusTimeline() -> Bool { super.makeFirstResponder(editor?.timeline.window === self ? editor?.timeline : nil) }

    /// The rail had the keyboard when the window went behind another one: Tab had put it there.
    private var railHadKeys = false

    override func resignKey() {
        railHadKeys = editor.map { firstResponder === $0.rail } ?? false
        super.resignKey()
    }

    /// Nothing had the keyboard when the window went behind another one.
    override func becomeKey() {
        super.becomeKey()
        if firstResponder === self { editor?.giveKeysToPlace() }
    }

    override func sendEvent(_ e: NSEvent) {
        guard editor?.palette == nil, e.type == .leftMouseDown || e.type == .rightMouseDown || e.type == .otherMouseDown else {
            super.sendEvent(e)
            if Self.releases.contains(e.type) { endedTyping = nil }
            return
        }
        // A typed value is set before the click does its work, and Space plays again.
        endedTyping = typing && !isText(under: e) ? .now : nil
        if endedTyping != nil { focusTimeline() }
        // A point edited with the keyboard stays picked through a drag.
        focusedCurve = firstResponder as? CurveEditor
        clicking = true
        super.sendEvent(e)
        clicking = false
        // What follows the mouse in a loop of its own has taken the release too.
        if let last = NSApp.currentEvent, Self.releases.contains(last.type) { endedTyping = nil }
        // A ring left by Tab goes with the next click.
        if !(firstResponder is KeepsKeysAfterClick), firstResponder !== focusedCurve { focusTimeline() }
        focusedCurve = nil
    }

    private static let releases: [NSEvent.EventType] = [.leftMouseUp, .rightMouseUp, .otherMouseUp]

    /// When a click ended typing, until its release has arrived.
    private var endedTyping: ContinuousClock.Instant?

    /// That click is still at work. A panel built again now, for the value
    /// that was typed, would take the pressed button away. The release can
    /// still be on its way when the mouse is up, and one that never comes
    /// holds nothing up for long.
    var holdsPanels: Bool {
        guard let at = endedTyping else { return false }
        return clicking || NSEvent.pressedMouseButtons != 0 || at.duration(to: .now) < .milliseconds(500)
    }

    /// Whether the mouse is over text that can be typed in or selected.
    private func isText(under e: NSEvent) -> Bool {
        var view = contentView?.superview?.hitTest(e.locationInWindow)
        while let v = view {
            if let t = v as? NSText { return t.isSelectable }
            if let f = v as? NSTextField { return f.isSelectable }
            view = v.superview
        }
        return false
    }

    override func makeFirstResponder(_ r: NSResponder?) -> Bool {
        if clicking, let r, r !== focusedCurve, !(r is KeepsKeysAfterClick) { return focusTimeline() }
        // On its way back to the screen AppKit gives the keyboard nobody had to
        // the first view that takes it. Tab only works in the key window.
        if !isKeyWindow, !railHadKeys, let editor, r === editor.rail { return super.makeFirstResponder(editor.placeKeys) }
        return super.makeFirstResponder(r)
    }

    private var textUndoManager: UndoManager? {
        (firstResponder as? NSTextView)?.undoManager ?? undoManager
    }

    @objc func undo(_ sender: Any?) {
        if typing {
            textUndoManager?.undo()
        } else {
            (windowController as? MainWindowController)?.undo(sender)
        }
    }

    @objc func redo(_ sender: Any?) {
        if typing {
            textUndoManager?.redo()
        } else {
            (windowController as? MainWindowController)?.redo(sender)
        }
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(MainWindowController.undo(_:)) {
            if typing {
                (NSApp.delegate as? AppDelegate)?.title(item, textUndoManager?.undoMenuItemTitle ?? "Undo")
                return textUndoManager?.canUndo == true
            }
            return (windowController as? MainWindowController)?.validateMenuItem(item) ?? false
        }
        if item.action == #selector(MainWindowController.redo(_:)) {
            if typing {
                (NSApp.delegate as? AppDelegate)?.title(item, textUndoManager?.redoMenuItemTitle ?? "Redo")
                return textUndoManager?.canRedo == true
            }
            return (windowController as? MainWindowController)?.validateMenuItem(item) ?? false
        }
        return super.validateMenuItem(item)
    }
}

extension MainWindowController {
    /// Whether the project's commands count right now: the editor is the
    /// window in front, with no sheet or comment on it and nobody typing in
    /// it. The menus, the keys and `runEntry` all ask this. What only opens a
    /// sheet or a panel may also be picked while typing.
    func takesCommands(whileTyping: Bool = false) -> Bool {
        guard let window = window as? EditorWindow, (NSApp.keyWindow ?? window) === window,
              palette == nil, fullPicture == nil, window.attachedSheet == nil,
              !CommentPopover.isShown, !projectPopup.isShown, !historyPopup.isShown, !agentPopup.isShown,
              !clipPanel.answerLine.popup.isShown else { return false }
        return whileTyping || !window.typing
    }

    /// A key pressed in the editor. True when it was used here; false hands
    /// it on to the menus and the view with the keyboard.
    func pressed(_ key: String, _ event: NSEvent) -> Bool {
        guard let window = window as? EditorWindow else { return false }
        let down = event.type == .keyDown
        let held = down && event.isARepeat, escape = down && event.keyCode == 53
        if let picture = fullPicture, picture.isKeyWindow || event.windowNumber == picture.windowNumber {
            return down && picture.take(key, code: event.keyCode, held: held)
        }
        guard event.windowNumber == window.windowNumber else { return false }
        // A button may hand focus to the palette, a field or the timeline.
        // The rest of that same press still belongs to the button.
        if held, event.keyCode == window.buttonKey { return true }
        if down && !held { window.buttonKey = nil }
        if let palette { return down && palette.take(key, event: event) }
        if key == "cmd+k", binding(key) == nil {
            if !held { togglePalette() }
            return true
        }
        if escape, planStrip.cancelCard() { return true }
        if key == "tab", planStrip.drag?.placing == true {
            if !held { planStrip.nextTake() }
            return true
        }
        if down, here == .edit, !window.typing, timeline.takeOverwriteKey(key) { return true }
        if welcome.take(key) { return true }
        if mediaPanel.takeFootageKey(key, code: down ? event.keyCode : nil, held: held) { return true }
        if escape, cancelHeld() || timeline.dragStarted && timeline.drag != nil && timeline.cancelDrag() { return true }
        if escape, projectPopup.cancelField() { return true }
        guard !key.isEmpty else { return false }
        // Adding a card moves focus to its text. Swallow just that shortcut's
        // repeats here so a held Delete still reaches the field editor.
        if held, event.modifierFlags.contains(.command), keyCounts("ui.addCard"), binding(key)?.tool == "ui.addCard" { return true }
        if escape, leaveSearch() { return true }
        if window.typing && !isPlaceKey(key) { return finishTyping(key, in: window) }
        if held, takesOnce(key) { return true }
        guard takesCommands(whileTyping: isPlaceKey(key)), key != "tab", key != "shift+tab" else { return false }
        let focused = window.firstResponder
        if let grid = focused as? FootageGrid, key == "delete" || key == "forwarddelete" || binding(key)?.tool == "clip.remove" {
            if !held { grid.delete(nil) }
            return true
        }
        if focused === rail, rail.take(key) { return true }
        if escape, here == .plan, planPlace.board.drag != nil { planPlace.board.cancel(); return true }
        if let view = focused as? TakesKeys, view.takes(key) {
            // Return presses a button as Space does; macOS leaves it out.
            guard let button = view as? NSButton else { return false }
            if key == "return" || key == "space" {
                if held { return true }
                window.buttonKey = event.keyCode
            }
            guard key == "return" else { return false }
            button.performClick(nil)
            return true
        }
        if place.showsPicture, project != nil, shuttle.take(binding(key), code: event.keyCode, held: held) { return true }
        if escape, here == .edit, timeline.cancelDrag() { return true }
        if key == "escape" {
            if focused !== timeline, focused !== playerView.overlay, focused !== window { return window.focusTimeline() }
        }
        if key == "delete" || key == "forwarddelete", focused === playerView.overlay, playerView.overlay.removePicked() { return true }
        if (NSApp.delegate as? AppDelegate)?.menuClaimsKey(event) == true { return false }
        return handleKey(key)
    }

    /// Return sets a typed value and Escape drops it; either way the timeline
    /// has the keyboard again, so ⌘Z takes the value back.
    private func finishTyping(_ key: String, in window: EditorWindow) -> Bool {
        guard key == "return" || key == "escape", let text = window.firstResponder as? NSTextView, !text.hasMarkedText(),
              let field = text.delegate as? SoftField, field.takesReturn else { return false }
        // A standalone number selects itself again for the next entry. A
        // slider value is done on Return and Undo belongs to the project.
        if key == "return", let number = field as? ScrubNumberField, !number.followsSlider { return false }
        if key == "escape" {
            field.giveUp()
            // What was typed may already be on the picture.
            if let project { preview(project) }
            endPreview()
        }
        let done = window.focusTimeline()
        if key == "return" { (field as? AddField)?.add() }
        return done
    }
}
