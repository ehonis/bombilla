import AppKit
import EditorCore
import EditorKit

/// Translates normalized keymap chords ("cmd+shift+z", "q", "shift+left") into
/// real AppKit menu key equivalents (for ⌘/⌃/⌥ bindings) or right-aligned hints
/// (for single-key bindings that must not hijack typing in text fields).
@MainActor
enum KeyChord {
    struct Parsed {
        let keyEquivalent: String
        let modifiers: NSEvent.ModifierFlags

        var usesMenuModifier: Bool {
            !modifiers.intersection([.command, .control, .option]).isEmpty
        }
    }

    private static let specialKeys: [String: String] = [
        "space": " ",
        "left": String(UnicodeScalar(NSLeftArrowFunctionKey)!),
        "right": String(UnicodeScalar(NSRightArrowFunctionKey)!),
        "up": String(UnicodeScalar(NSUpArrowFunctionKey)!),
        "down": String(UnicodeScalar(NSDownArrowFunctionKey)!),
        "home": String(UnicodeScalar(NSHomeFunctionKey)!),
        "end": String(UnicodeScalar(NSEndFunctionKey)!),
        "pageup": String(UnicodeScalar(NSPageUpFunctionKey)!),
        "pagedown": String(UnicodeScalar(NSPageDownFunctionKey)!),
        "delete": String(UnicodeScalar(NSBackspaceCharacter)!),
        "forwarddelete": String(UnicodeScalar(NSDeleteCharacter)!),
        "return": "\r",
        "escape": "\u{1B}",
        "tab": "\t",
    ]

    static func parse(_ key: String) -> Parsed? {
        let parts = Keymap.normalize(key).split(separator: "+").map(String.init)
        guard let last = parts.last, !last.isEmpty else { return nil }
        var mods: NSEvent.ModifierFlags = []
        for p in parts.dropLast() {
            switch p {
            case "ctrl": mods.insert(.control)
            case "alt": mods.insert(.option)
            case "shift": mods.insert(.shift)
            case "cmd": mods.insert(.command)
            default: break
            }
        }
        let eq = specialKeys[last] ?? last.lowercased()
        return Parsed(keyEquivalent: eq, modifiers: mods)
    }

    /// Formats a menu item with a clean title plus a right-aligned hint glyph
    /// for single-key shortcuts (no ⌘/⌃/⌥).
    static func hintAttributedTitle(_ title: String, hint: String, tabStop: CGFloat) -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.tabStops = [NSTextTab(textAlignment: .right, location: tabStop)]
        let font = NSFont.menuFont(ofSize: 0)
        let out = NSMutableAttributedString(string: title, attributes: [.font: font, .paragraphStyle: para])
        out.append(NSAttributedString(string: "\t" + hint, attributes: [
            .font: font,
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: para,
        ]))
        return out
    }

    /// A menu item's key as the keymap writes it ("shift+cmd+e"), or nil without one.
    static func name(of item: NSMenuItem) -> String? {
        let key = item.keyEquivalent, mods = item.keyEquivalentModifierMask
        guard !key.isEmpty else { return nil }
        var parts: [String] = []
        if mods.contains(.control) { parts.append("ctrl") }
        if mods.contains(.option) { parts.append("alt") }
        if mods.contains(.shift) || (key.lowercased() != key && key.uppercased() == key) { parts.append("shift") }
        if mods.contains(.command) { parts.append("cmd") }
        parts.append(specialKeys.first { $0.value == key }?.key ?? key.lowercased())
        return parts.joined(separator: "+")
    }

    /// A menu item's key as people read it: "⇧⌘E", "fn F".
    static func glyphs(of item: NSMenuItem) -> String? {
        name(of: item).map { (item.keyEquivalentModifierMask.contains(.function) ? "fn " : "") + AppDelegate.glyphs($0) }
    }

    /// Applies a live keymap binding (or clears it) on a menu item.
    static func apply(_ bindingKey: String?, baseTitle: String, to item: NSMenuItem, tabStop: CGFloat) {
        if let key = bindingKey, let parsed = parse(key) {
            if parsed.usesMenuModifier {
                item.attributedTitle = nil
                item.title = baseTitle
                item.keyEquivalent = parsed.keyEquivalent
                item.keyEquivalentModifierMask = parsed.modifiers
            } else {
                item.keyEquivalent = ""
                item.keyEquivalentModifierMask = []
                item.title = baseTitle
                item.attributedTitle = hintAttributedTitle(baseTitle, hint: AppDelegate.glyphs(key), tabStop: tabStop)
            }
        } else {
            item.keyEquivalent = ""
            item.keyEquivalentModifierMask = []
            item.attributedTitle = nil
            item.title = baseTitle
        }
    }
}

extension AppDelegate: NSMenuItemValidation {
    /// Watches the keymap store so an agent calling `keymap.set` or `keymap.reset`
    /// updates the menu bar, tooltips and Shortcuts window immediately.
    func followKeymap() {
        Task { [weak self] in
            guard let stream = self?.runtime.keymap.changes() else { return }
            for await _ in stream {
                await MainActor.run { self?.refreshMenuKeys() }
            }
        }
    }

    /// Puts the current binding of each entry onto its menu item: real key
    /// equivalents when using ⌘/⌃/⌥, right-aligned hints for single keys. A
    /// fixed item whose key the person gave to something else goes without.
    func refreshMenuKeys() {
        let keymap = runtime.keymap.current
        // Measure one tidy right-aligned tab stop per submenu so hints line up.
        let font = NSFont.menuFont(ofSize: 0)
        tabStops = [:]
        for item in entries {
            guard let menu = item.menu, let e = item.representedObject as? Entry else { continue }
            let w = (e.title as NSString).size(withAttributes: [.font: font]).width
            tabStops[ObjectIdentifier(menu)] = max(tabStops[ObjectIdentifier(menu)] ?? 180, ceil(w) + 56)
        }
        for item in entries { if let e = item.representedObject as? Entry { title(item, e.title) } }
        refreshUndoMenuItems()
        let taken = Set(keymap.working.map { Keymap.normalize($0.key) })
        for f in fixedKeys {
            (f.item.keyEquivalent, f.item.keyEquivalentModifierMask) = (f.key, f.mods)
            if let name = KeyChord.name(of: f.item), taken.contains(Keymap.normalize(name)) { (f.item.keyEquivalent, f.item.keyEquivalentModifierMask) = ("", []) }
        }
        refreshPlanKeys()
        window?.refreshTooltips()
        shortcutsWindow?.reload()
        settingsWindow?.reloadKeys()
        window?.historyList.refreshNote()
    }

    /// New Project keeps ⌘N outside a film's Plan. Inside it the same
    /// key makes a card unless the person has given it to something else.
    func refreshPlanKeys() {
        guard let window, let projectItem = menuItem(for: #selector(newProject(_:))) else { return }
        let plan = window.here == .plan && window.project != nil
        let keymap = runtime.keymap.current
        for item in entries {
            guard let e = item.representedObject as? Entry, e.tool == "ui.addCard" || e.tool == "ui.moveCard" else { continue }
            if plan { title(item, e.title) } else { item.keyEquivalent = ""; item.attributedTitle = nil }
        }
        let tool = keymap.binding(key: "cmd+n")?.tool
        let free = tool == nil || (!plan && tool == "ui.addCard")
        projectItem.keyEquivalent = free ? "n" : ""
        projectItem.keyEquivalentModifierMask = free ? .command : []
    }

    /// Gives an entry's item its title and the key it has now.
    func title(_ item: NSMenuItem, _ title: String) {
        guard let e = item.representedObject as? Entry else { return }
        KeyChord.apply(runtime.keymap.current.key(for: e.tool, e.args), baseTitle: title, to: item, tabStop: item.menu.flatMap { tabStops[ObjectIdentifier($0)] } ?? 220)
    }

    /// Updates Undo and Redo menu titles after an edit, undo, redo or close.
    func refreshUndoMenuItems() {
        if let i = undoMenuItem { title(i, window?.undoMenuTitle ?? "Undo") }
        if let i = redoMenuItem { title(i, window?.redoMenuTitle ?? "Redo") }
    }

    /// The glyphs of the key bound to a tool now, for words on screen; nil without one.
    func glyphs(tool: String, args: JSONValue? = nil) -> String? {
        runtime.keymap.current.key(for: tool, args).map(Self.glyphs)
    }

    /// Live tooltip helper: appends the active shortcut from the keymap, never hardcoded.
    func tooltip(_ label: String, tool: String, args: JSONValue? = nil) -> String {
        glyphs(tool: tool, args: args).map { "\(label) (\($0))" } ?? label
    }

    /// The same for a fixed menu item (⌘E, ⌘I, ⇧⌘I, ⌘N, ⌘O).
    func tooltip(_ label: String, menuAction: Selector) -> String {
        menuItem(for: menuAction).flatMap(KeyChord.glyphs).map { "\(label) (\($0))" } ?? label
    }

    /// The same for a View › tab item (⌥⌘1…⌥⌘7).
    func tooltip(_ label: String, tab: String) -> String {
        menuItem(where: { $0.action == #selector(showTab(_:)) && ($0.representedObject as? String) == tab }).flatMap(KeyChord.glyphs).map { "\(label) (\($0))" } ?? label
    }

    func menuItem(for action: Selector) -> NSMenuItem? {
        menuItem(where: { $0.action == action })
    }

    func menuItem(where predicate: (NSMenuItem) -> Bool) -> NSMenuItem? {
        func search(_ menu: NSMenu?) -> NSMenuItem? {
            for item in menu?.items ?? [] {
                if predicate(item) { return item }
                if let found = search(item.submenu) { return found }
            }
            return nil
        }
        return search(NSApp.mainMenu)
    }

    /// True if any item in the main menu claims this key-down event via a real key equivalent.
    func menuClaimsKey(_ event: NSEvent) -> Bool {
        guard !event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
        let key = Keymap.normalize(MainWindowController.keyString(event))
        return menuItem(where: { !$0.isHidden && !$0.keyEquivalentModifierMask.contains(.function) && KeyChord.name(of: $0).map(Keymap.normalize) == key }) != nil
    }

    /// Opens the project package in Finder (File › Reveal Project in Finder).
    @objc func revealProject(_ sender: Any?) {
        guard let url = window.window?.representedURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Resolve editing actions just as AppKit does. During a self-test the
    /// editor can be visible without the app having a key window.
    func enabled(_ item: NSMenuItem) -> Bool {
        if let target = item.target { return (target as? NSMenuItemValidation)?.validateMenuItem(item) ?? item.isEnabled }
        guard let action = item.action else { return false }
        let host = NSApp.keyWindow ?? window?.window
        var current: NSResponder? = host?.firstResponder ?? host
        while let responder = current {
            if responder.responds(to: action) {
                return (responder as? NSMenuItemValidation)?.validateMenuItem(item) ?? true
            }
            current = responder.nextResponder
        }
        guard let target = NSApp.target(forAction: action) else { return false }
        return (target as? NSMenuItemValidation)?.validateMenuItem(item) ?? true
    }

    /// Single keys have a hint after a tab, never a real equivalent.
    func menuWords(_ item: NSMenuItem) -> (title: String, hint: String?) {
        guard let text = item.attributedTitle?.string, let tab = text.firstIndex(of: "\t") else { return (item.title, nil) }
        return (String(text[..<tab]), String(text[text.index(after: tab)...]))
    }

    /// Every menu's titles, real key equivalents, hints and enabled state.
    func menuSnapshot() -> [JSONValue] {
        func dump(_ menu: NSMenu) -> JSONValue {
            var rows: [JSONValue] = []
            for item in menu.items {
                if item.isSeparatorItem || item.isHidden { continue }
                if let sub = item.submenu {
                    rows.append(.object(["title": .string(item.title), "submenu": dump(sub)]))
                    continue
                }
                let enabled = self.enabled(item)
                let shortcut = KeyChord.glyphs(of: item)
                let (cleanTitle, hint) = menuWords(item)
                var obj: [String: JSONValue] = [
                    "title": .string(cleanTitle),
                    "enabled": .bool(enabled),
                ]
                if let shortcut { obj["keyEquivalent"] = .string(shortcut) }
                if let hint { obj["hint"] = .string(hint) }
                rows.append(.object(obj))
            }
            return .array(rows)
        }
        return (NSApp.mainMenu?.items ?? []).compactMap { top in
            guard let sub = top.submenu else { return nil }
            return .object(["menu": .string(top.title), "items": dump(sub)])
        }
    }

    // MARK: NSMenuItemValidation

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let window else { return true }
        let hasProject = window.project != nil
        switch item.action {
        case #selector(revealProject(_:)):
            return hasProject && window.window?.representedURL != nil
        case #selector(cancelExport(_:)):
            return window.isExporting
        case #selector(showPalette(_:)):
            return window.fullPicture == nil && window.window?.attachedSheet == nil
        case #selector(showAccounts(_:)), #selector(showPost(_:)):
            return window.takesCommands(whileTyping: true)
        case #selector(showHistory(_:)), #selector(showNotes(_:)):
            return hasProject
        case #selector(closeProject(_:)), #selector(projectSettings(_:)), #selector(importMedia(_:)), #selector(insertLayer(_:)),
             #selector(verifyExport(_:)), #selector(showTab(_:)), #selector(zoomIn(_:)), #selector(zoomOut(_:)), #selector(zoomToFit(_:)):
            // Text is a layer of its own, so ⌘T while typing would edit the film.
            return hasProject && window.takesCommands(whileTyping: item.action != #selector(insertLayer(_:)))
        case #selector(makePreviews(_:)), #selector(copyFootage(_:)), #selector(findFootage(_:)):
            return window.project?.media.isEmpty == false && window.takesCommands(whileTyping: true)
        case #selector(exportFile(_:)), #selector(saveFrame(_:)):
            return window.hasClips && window.takesCommands(whileTyping: true)
        case #selector(compareVersions(_:)):
            return (window.project?.versions.count ?? 0) >= 2 && window.takesCommands(whileTyping: true)
        case #selector(runEntry(_:)):
            guard let e = item.representedObject as? Entry else { return false }
            if ["ui.copyGrade", "ui.pasteGrade"].contains(e.tool) { item.toolTip = window.gradeProblem(paste: e.tool == "ui.pasteGrade") }
            return window.takesCommands(whileTyping: e.whileTyping) && window.works(e.tool, e.args)
        default:
            return true
        }
    }
}

// MARK: Responder-chain editing actions and validation on MainWindowController

extension MainWindowController: NSMenuItemValidation {
    @objc func undo(_ sender: Any?) {
        guard project != nil, takesCommands() else { return }
        runBinding(tool: "history.undo", args: .object(["whole": .bool(true)]))
    }

    @objc func redo(_ sender: Any?) {
        guard project != nil, takesCommands() else { return }
        runBinding(tool: "history.redo", args: .object(["whole": .bool(true)]))
    }

    @objc func delete(_ sender: Any?) {
        guard takesCommands(), keyCounts("clip.remove") else { return }
        if window?.firstResponder === playerView.overlay, playerView.overlay.removePicked() { return }
        runBinding(tool: "clip.remove", args: .object(["ids": .string("$selection")]))
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let app = NSApp.delegate as? AppDelegate
        switch item.action {
        case #selector(MainWindowController.undo(_:)):
            app?.title(item, undoMenuTitle)
            return takesCommands() && project != nil && canUndo
        case #selector(MainWindowController.redo(_:)):
            app?.title(item, redoMenuTitle)
            return takesCommands() && project != nil && canRedo
        case #selector(NSText.copy(_:)):
            return takesCommands() && keyCounts("ui.copy") && project != nil && !timeline.selection.isEmpty
        case #selector(NSText.cut(_:)):
            return takesCommands() && !timeline.selection.isEmpty && works("clip.remove", .object(["ids": .string("$selection")]))
        case #selector(NSText.paste(_:)):
            return takesCommands() && works("ui.paste", nil)
        case #selector(NSText.delete(_:)):
            if takesCommands(), keyCounts("clip.remove"), window?.firstResponder === playerView.overlay, playerView.overlay.picked != nil { return true }
            return takesCommands() && works("clip.remove", .object(["ids": .string("$selection")]))
        case #selector(NSText.selectAll(_:)):
            return takesCommands() && keyCounts("ui.select") && hasClips
        default:
            return true
        }
    }

    var hasClips: Bool { project?.tracks.contains { !$0.clips.isEmpty } == true }

    /// Whether running this now would do something. Asked for every item each
    /// time a menu opens, and before a key runs one: it only reads.
    func works(_ tool: String, _ args: JSONValue?) -> Bool {
        guard keyCounts(tool) else { return false }
        if tool == "ui.place" { return placeAvailable(args) }
        guard let project else { return false }
        switch tool {
        case "ui.moveCard": return planPlace.board.canMove(Int(args?["by"]?.doubleValue ?? 0))
        case "ui.split":
            let at = (timeline.pendingSeek ?? runtime.player.currentTime).snapped(to: project.settings.frameRate)
            return Blade.atPlayhead(at, selection: timeline.selection, all: args?["all"] == .bool(true), in: project).why == nil
        case "timeline.deleteToEdge":
            guard let side = args?["side"]?.stringValue.flatMap(DeleteToClipEdge.Side.init) else { return false }
            let at = (timeline.pendingSeek ?? runtime.player.currentTime).snapped(to: project.settings.frameRate)
            return Blade.toEdge(at, side, selection: timeline.selection, in: project).why == nil
        case "ui.paste":
            guard let board = clipboard, board.project == project.id, !board.clips.isEmpty else { return false }
            let locked = Set(project.tracks.filter(\.locked).map(\.id))
            return !board.clips.contains { locked.contains($0.track) }
        case "ui.copyGrade", "ui.pasteGrade": return gradeProblem(paste: tool == "ui.pasteGrade") == nil
        case "ui.mark": return args?["clear"] == .bool(true) ? timeline.markedRange != nil : hasClips
        case "clip.nudge": return project.takes("ui.nudge", clips: timeline.selection, args)
        case "ui.duplicate": return project.takes("clip.duplicate", clips: timeline.selection)
        case "ui.deleteRange": return timeline.markedRange != nil
        case "ui.select":
            if case .array(let a) = args?["ids"], a.isEmpty { return !timeline.selection.isEmpty || timeline.pickedGap != nil || timeline.markedRange != nil }
            if args?["ids"] == .string("$later") { return !Blade.later(timeline.pendingSeek ?? runtime.player.currentTime, in: project).isEmpty }
            return hasClips
        case "ui.loop", "ui.followPlayhead", "ui.fullPicture": return place.showsPicture && hasClips
        case "audio.applySilenceCuts", "audio.normalize": return hasClips && project.tracks.first { $0.kind == .main }?.locked == false
        case _ where tool.hasPrefix("player."): return hasClips
        case "clip.remove" where timeline.selection.isEmpty && (timeline.pickedGap != nil || timeline.markedRange != nil): return true
        default:
            return project.takes(tool, clips: args?["ids"] == .string("$copied") ? Set(copiedClips) : timeline.selection,
                                 at: timeline.pendingSeek ?? runtime.player.currentTime, on: timeline.selectedTracks, args)
        }
    }
}
