import AppKit
import EditorCore
import EditorKit

/// The menu bar. A single key stands in the key column like any other, and
/// only to be read: without ⌘, ⌃ or ⌥ it belongs to the window, or to the
/// text being typed.
final class MenuBar: NSMenu {
    /// The key that is running an item right now; nil when one is picked in a menu.
    /// Menus work on the main thread only, which AppKit doesn't say of NSMenu.
    private(set) nonisolated(unsafe) static var pressing: NSEvent?

    static func takes(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags
        // The arrows come with fn too, without anyone holding it.
        return !mods.isDisjoint(with: [.command, .control, .option]) || mods.contains(.function) && e.specialKey == nil
    }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard Self.takes(e) else { return false }
        Self.pressing = e
        defer { Self.pressing = nil }
        // AppKit gives ⇧⌘F from a program that leaves the letter small to ⌘F.
        guard e.modifierFlags.contains(.shift), let (menu, _) = exact(e, in: self) else { return super.performKeyEquivalent(with: e) }
        // Bringing it up to date can move the key to another item.
        nonisolated(unsafe) let found = menu
        MainActor.assumeIsolated { found.delegate?.menuNeedsUpdate?(found) }
        menu.update()
        guard let (menu, i) = exact(e, in: menu), menu.items[i].isEnabled else { return false }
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

    /// Brings the two items up to date when what a drop does changed: their check mark and their key.
    func refreshLanding() {
        guard window != nil else { return }
        for menu in Set(entries.filter { ($0.representedObject as? Entry)?.tool == "ui.landing" }.compactMap(\.menu)) { menuNeedsUpdate(menu) }
    }

    /// The arguments an item runs with. The key that changes between two items
    /// does just that, whichever of them it stands on.
    func arguments(of e: Entry) -> JSONValue? {
        guard e.tool == "ui.landing", let pressed = MenuBar.pressing, let key = runtime.keymap.current.key(for: e.tool, nil),
              Keymap.normalize(key) == Keymap.normalize(MainWindowController.keyString(pressed)) else { return e.args }
        return nil
    }

    // MARK: ⌘S

    /// There is nothing to save: every change is written as it is made. Only
    /// what is being typed has to be set first.
    @objc func saveProject(_ sender: Any?) {
        guard window.setTyped() else { return }
        let said = window.message?.1
        Task {
            // A value the film refuses says so itself.
            await InspectorEdits.settled()
            if window.message?.1 == said { window.show("Saved automatically") }
        }
    }
}

extension MainWindowController {
    /// Sets what is being typed. Text can be typed on; a number is done, as with Return.
    /// It never adds anything: a comment is added with Return. False when something
    /// typed is not in the film, and then the window says what.
    func setTyped() -> Bool {
        guard let window = window as? EditorWindow, window.typing, let text = window.firstResponder as? NSTextView, !text.hasMarkedText() else { return true }
        if text.isFieldEditor {
            guard let field = text.delegate as? NSTextField, !(field is NSSearchField) else { return true }
            if let rename = InlineRename.current, rename.field === field { rename.commit(); return true }
            if let adds = (field as? AddField)?.adds {
                guard !text.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
                show("Your \(adds) isn’t added yet. Return adds it")
                return false
            }
            let said = message?.1
            if (field as? SoftField)?.refusesTyped == true {
                // Some fields say what they take.
                let empty = text.string.trimmingCharacters(in: .whitespaces).isEmpty
                if message?.1 == said { show(empty ? "Type a value, or press Escape to keep the old one" : "“\(text.string)” doesn’t fit here, so it isn’t set") }
                NSSound.beep()
                return false
            }
            if field is ScrubNumberField { window.focusTimeline(); return true }
            field.validateEditing()
            field.sendAction(field.action, to: field.target)
            return true
        }
        let at = text.selectedRange()
        window.focusTimeline()
        guard text.window === window else { return true }
        window.makeFirstResponder(text)
        text.setSelectedRange(NSIntersectionRange(at, NSRange(location: 0, length: (text.string as NSString).length)))
        return true
    }

    // MARK: ⌘F

    /// The search field that is in front where the person is; none where there is nothing to look in.
    var searchInFront: NSSearchField? {
        switch here {
        case .edit: editPlace.showsLibrary && editPlace.library.tab == "Words" && !wordsPanel.search.isHiddenOrHasHiddenAncestor ? wordsPanel.search : mediaPanel.browser.search
        case .footage: footagePlace.card.browser.search
        case .plan: planPlace.tab == "Agent notes" && !planPlace.notes.search.isHiddenOrHasHiddenAncestor ? planPlace.notes.search : nil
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
        if field === planPlace.notes.search { planPlace.notes.endSearch(); window?.makeFirstResponder(planPlace.notes.list); return true }
        if field === wordsPanel.search { wordsPanel.find(); window?.makeFirstResponder(wordsPanel.text); return true }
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
