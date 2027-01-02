import AppKit
import EditorCore
import EditorKit

/// The menu bar. A single key stands in the key column like any other, and
/// only to be read: without ⌘, ⌃ or ⌥ it belongs to the window, or to the
/// text being typed.
final class MenuBar: NSMenu {
    static func takes(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags
        // The arrows come with fn too, without anyone holding it.
        return !mods.isDisjoint(with: [.command, .control, .option]) || mods.contains(.function) && e.specialKey == nil
    }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard Self.takes(e) else { return false }
        // AppKit gives ⇧⌘F from a program that leaves the letter small to ⌘F.
        guard e.modifierFlags.contains(.shift), let (menu, i) = exact(e, in: self) else { return super.performKeyEquivalent(with: e) }
        menu.update()
        guard menu.items.indices.contains(i), menu.items[i].isEnabled else { return false }
        menu.performActionForItem(at: i)
        return true
    }

    /// The item with this key and just these modifiers.
    private func exact(_ e: NSEvent, in menu: NSMenu) -> (NSMenu, Int)? {
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift]), key = e.charactersIgnoringModifiers?.lowercased() ?? ""
        for (i, item) in menu.items.enumerated() {
            if let sub = item.submenu { if let found = exact(e, in: sub) { return found } }
            else if !key.isEmpty, !item.isHidden, item.keyEquivalent == key, item.keyEquivalentModifierMask == mods { return (menu, i) }
        }
        return nil
    }
}

extension String {
    /// A tab's name as a menu writes it: "On the day" is On the Day.
    var inMenu: String {
        split(separator: " ").enumerated().map { i, w in
            i > 0 && ["a", "and", "at", "in", "of", "on", "or", "the", "to", "with"].contains(w) ? String(w) : w.prefix(1).uppercased() + w.dropFirst()
        }.joined(separator: " ")
    }
}

extension AppDelegate {
    // MARK: the panels of a place

    /// View lists the panels that are on screen now, numbered from the left.
    func refreshPanels() {
        guard let window else { return }
        let tabs = window.place.tabs
        panelHeading?.isHidden = tabs.isEmpty
        for (i, item) in panelItems.enumerated() {
            let tab = tabs.indices.contains(i) ? tabs[i] : nil
            item.isHidden = tab == nil
            item.title = tab?.inMenu ?? ""
            item.representedObject = tab
        }
        window.place.label(tabs.indices.map { i in panelItems.indices.contains(i) ? KeyChord.glyphs(of: panelItems[i]) : nil })
    }

    @objc func showTab(_ sender: NSMenuItem) {
        guard let tab = sender.representedObject as? String else { return }
        window.go(to: window.here, tab: tab)
    }

    // MARK: keys

    /// The key an entry's item shows.
    func key(of e: Entry) -> String? {
        let keymap = runtime.keymap.current
        if let own = keymap.key(for: e.tool, e.args) { return own }
        // One key changes between the two, so it stands on the one it would turn on.
        guard e.tool == "ui.landing", let window, e.args?["mode"]?.stringValue != window.timelineSettings.landing.rawValue else { return nil }
        return keymap.key(for: e.tool, nil)
    }

    // MARK: ⌘S

    /// There is nothing to save: every change is written as it is made. Only
    /// what is being typed has to be set first.
    @objc func saveProject(_ sender: Any?) {
        window.setTyped()
        window.show("Saved automatically")
    }
}

extension MainWindowController {
    /// Sets what is being typed. Text can be typed on; a number is done, as with Return.
    func setTyped() {
        guard let window = window as? EditorWindow, window.typing, let text = window.firstResponder as? NSTextView, !text.hasMarkedText() else { return }
        if text.isFieldEditor {
            guard let field = text.delegate as? NSTextField, !(field is NSSearchField) else { return }
            if field is ScrubNumberField { window.focusTimeline(); return }
            field.validateEditing()
            field.sendAction(field.action, to: field.target)
            return
        }
        let at = text.selectedRange()
        window.focusTimeline()
        guard text.window === window else { return }
        window.makeFirstResponder(text)
        text.setSelectedRange(NSIntersectionRange(at, NSRange(location: 0, length: (text.string as NSString).length)))
    }

    // MARK: ⌘F

    /// The search field that is in front where the person is.
    var searchInFront: NSSearchField? {
        switch here {
        case .edit: editPlace.showsLibrary && editPlace.library.tab == "Words" && !wordsPanel.search.isHiddenOrHasHiddenAncestor ? wordsPanel.search : mediaPanel.browser.search
        case .footage: footagePlace.card.browser.search
        case .plan: planPlace.tab == "Agent notes" ? planPlace.notes.search : nil
        case .color, .share: nil
        }
    }

    @objc func find(_ sender: Any?) {
        guard project != nil, takesCommands(whileTyping: true), let field = searchInFront else { return }
        if field === mediaPanel.browser.search { go(to: .edit, tab: "Media") }
        window?.makeFirstResponder(field)
    }

    /// Esc ends a search: everything is listed again, and the list has the keyboard.
    func leaveSearch() -> Bool {
        guard let text = window?.firstResponder as? NSTextView, !text.hasMarkedText(), let field = text.delegate as? NSSearchField else { return false }
        field.clearSearch()
        let grid = [mediaPanel.browser, footagePlace.card.browser].first { $0.search === field }?.grid
        window?.makeFirstResponder(grid.flatMap { $0.items.isEmpty ? nil : $0 } ?? placeKeys)
        return true
    }
}

extension NSSearchField {
    /// Empties it and tells its list.
    func clearSearch() {
        guard !stringValue.isEmpty || currentEditor()?.string.isEmpty == false else { return }
        stringValue = ""
        currentEditor()?.string = ""
        delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: self))
        if let action { sendAction(action, to: target) }
    }
}

extension SettingsWindow {
    @objc func find(_ sender: Any?) { window?.makeFirstResponder(search) }
}

extension ShortcutsWindow {
    @objc func find(_ sender: Any?) { window?.makeFirstResponder(filter) }
}
