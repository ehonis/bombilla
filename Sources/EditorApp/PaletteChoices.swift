import AppKit
import EditorCore
import EditorKit

extension Palette {
    struct Choice {
        let title: String
        let group: String
        var key: String
        let why: String?
        let run: @MainActor () -> Void

        init(_ title: String, _ group: String, _ key: String = "", why: String? = nil, run: @escaping @MainActor () -> Void) {
            (self.title, self.group, self.key, self.why, self.run) = (title, group, key, why, run)
        }

        func rank(_ words: [String]) -> Int? {
            let name = title.lowercased()
            if words.count == 1, name == words[0] { return 0 }
            if name.hasPrefix(words.joined(separator: " ")) { return 1 }
            if words.allSatisfy(name.contains) { return 2 }
            let text = name + " " + group.lowercased() + " " + key.lowercased()
            if words.allSatisfy(text.contains) { return 3 }
            // Initials, such as "sap" for Split at Playhead.
            let initials = String(name.split(whereSeparator: { !$0.isLetter }).compactMap(\.first))
            return words.count == 1 && initials.hasPrefix(words[0]) ? 4 : nil
        }
    }
}

extension MainWindowController {
    /// The actual menu items, including submenus and responder actions.
    /// Entry carries the clean title and arguments on both menu layouts.
    func paletteChoices(undo: Bool, redo: Bool, keymap: Keymap? = nil) -> [Palette.Choice] {
        guard let app = NSApp.delegate as? AppDelegate else { return [] }
        var choices: [Palette.Choice] = []
        let bindings = (keymap ?? runtime.keymap.current).bindings
        var offered: [(String, JSONValue)] = []
        var titles: [String: Int] = [:]
        func command(_ choice: Palette.Choice) {
            let title = choice.title.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "…"))
            if let i = titles[title] {
                let key = choice.key
                if !key.isEmpty, key != choices[i].key {
                    choices[i].key = [choices[i].key, key].filter { !$0.isEmpty }.joined(separator: "  ")
                }
                return
            }
            titles[title] = choices.count
            choices.append(choice)
        }
        var used = Set<String>()
        let needProject = project == nil ? "Open a project first" : nil
        let hasClips = project?.tracks.contains { !$0.clips.isEmpty } == true
        let pick = timeline.selection.isEmpty ? "Select a clip first" : nil
        let paste = copiedClips.isEmpty ? "Copy a clip first" : nil

        func reason(_ tool: String, _ args: JSONValue?) -> String? {
            if tool == "ui.place", args?["library"] == nil && args?["inspector"] == nil { return nil }
            if let needProject { return needProject }
            if !keyCounts(tool) { return "Go to Edit first" }
            if tool.hasPrefix("player.") || ["ui.loop", "ui.fullPicture"].contains(tool) { return hasClips ? nil : "Add a clip first" }
            if tool == "history.undo", !undo { return "Nothing to undo" }
            if tool == "history.redo", !redo { return "Nothing to redo" }
            if tool == "ui.select", args?["ids"] == .string("$all"), !hasClips { return "Add a clip first" }
            if tool == "ui.paste" { return paste }
            if ["timeline.deleteToEdge", "clip.freezeFrame", "timeline.closeGaps", "audio.applySilenceCuts", "audio.normalize"].contains(tool), !hasClips { return "Add a clip first" }
            if tool == "ui.split", let project {
                return Blade.atPlayhead(runtime.player.currentTime.snapped(to: project.settings.frameRate), selection: timeline.selection, in: project).why
            }
            if tool == "ui.deleteRange" || tool == "ui.mark" && args?["clear"] == .bool(true) {
                return timeline.markedRange == nil ? "Mark a range first" : nil
            }
            if tool == "clip.remove", timeline.markedRange != nil { return nil }
            if args?["ids"] == .string("$selection") || ["ui.copy", "ui.duplicate"].contains(tool) { return pick }
            if tool == "ui.select", args?["ids"] == .array([]), timeline.markedRange == nil { return pick }
            return nil
        }

        func add(_ name: String, _ group: String, _ tool: String, _ args: JSONValue?, item: NSMenuItem? = nil) {
            // A binding is data, possibly supplied by an agent. Never offer
            // the send tool or any way to change posting permissions.
            let nameForTool = tool.lowercased().replacingOccurrences(of: "_", with: ".")
            guard !nameForTool.hasPrefix("post."), nameForTool != "ui.key",
                  !(nameForTool.hasPrefix("ui.") && nameForTool.hasSuffix("test")) else { return }
            let arguments = args ?? .object([:])
            guard !offered.contains(where: { $0 == nameForTool && $1 == arguments }) else { return }
            offered.append((nameForTool, arguments))
            let matches = bindings.filter { $0.tool == tool && ($0.args ?? .object([:])) == (args ?? .object([:])) }
            used.formUnion(matches.map(\.key))
            let keys = matches.map { AppDelegate.glyphs($0.key) }.joined(separator: "  ")
            var why = reason(tool, args)
            if why == nil, let item, (item.target as? NSMenuItemValidation)?.validateMenuItem(item) == false { why = "Unavailable in this view" }
            command(.init(name, group, keys, why: why) { [weak self] in self?.runBinding(tool: tool, args: args) })
        }

        func visit(_ menu: NSMenu, _ group: String) {
            for item in menu.items where app.menuItems.contains(item) && !item.isSeparatorItem && !item.isHidden {
                if let sub = item.submenu {
                    if sub.title != "Open Recent" { visit(sub, sub.title) }
                    continue
                }
                if let entry = item.representedObject as? AppDelegate.Entry {
                    add(entry.title, group, entry.tool, entry.args, item: item)
                    continue
                }
                guard let action = item.action, action != #selector(AppDelegate.showPalette(_:)), !item.title.isEmpty else { continue }
                let key = Palette.shortcut(item)
                var why: String?
                switch action {
                case #selector(NSText.copy(_:)): add(item.title, group, "ui.copy", nil); continue
                case #selector(NSText.paste(_:)): add(item.title, group, "ui.paste", nil); continue
                case #selector(NSText.selectAll(_:)): add(item.title, group, "ui.select", .object(["ids": .string("$all")])); continue
                case #selector(NSText.cut(_:)): why = needProject ?? pick ?? (keyCounts("clip.remove") ? nil : "Go to Edit first")
                case #selector(AppDelegate.showAccounts(_:)), #selector(AppDelegate.showNotes(_:)): why = needProject
                case #selector(AppDelegate.cancelExport(_:)): why = exportButton.progress == nil ? "No export running" : nil
                case #selector(AppDelegate.saveFrame(_:)): why = needProject ?? (hasClips ? nil : "Add a clip first")
                case #selector(AppDelegate.compareVersions(_:)): why = (project?.versions.count ?? 0) < 2 ? "Make a second version first" : nil
                case #selector(AppDelegate.newProject(_:)), #selector(AppDelegate.openProject(_:)), #selector(AppDelegate.otherMacs(_:)): break
                default:
                    if ["File", "Footage", "Insert"].contains(group) || action == #selector(AppDelegate.showTab(_:)) || action == #selector(AppDelegate.showHistory(_:)) { why = needProject }
                }
                let target = item.target ?? NSApp.target(forAction: action, to: nil, from: item) as AnyObject?
                if why == nil, target == nil || (target as? NSMenuItemValidation)?.validateMenuItem(item) == false { why = "Unavailable in this view" }
                command(.init(item.title, group, key, why: why) { NSApp.sendAction(action, to: item.target, from: item) })
            }
        }

        for top in NSApp.mainMenu?.items ?? [] {
            if let menu = top.submenu { visit(menu, top.title) }
        }
        for b in bindings where !used.contains(b.key) {
            let name = ShortcutsWindow.describe(b, entries: app.entries)
            if choices.contains(where: { $0.title == name && $0.key == AppDelegate.glyphs(b.key) }) { continue }
            add(name, ShortcutsWindow.group(b.tool), b.tool, b.args)
        }
        for place in places {
            for tab in place.tabs {
                command(.init(tab, place.name.title, why: needProject) { [weak self] in self?.go(to: place.name, tab: tab) })
            }
        }
        for path in runtime.editor.settings.current.recentProjects where FileManager.default.fileExists(atPath: path) {
            let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            choices.append(.init(name, "Recent film") { [weak self] in self?.runBinding(tool: "project.open", args: .object(["path": .string(path)])) })
        }
        if let project {
            let names = Dictionary(uniqueKeysWithValues: project.media.map { ($0.id, $0.name) })
            for track in project.tracks {
                for clip in track.clips {
                    let name = names[clip.asset] ?? clip.id.raw
                    choices.append(.init(name, "Clip · " + track.name, Self.format(clip.start)) { [weak self] in self?.visit(clip.start, clip.id) })
                }
            }
            for mark in project.markers {
                choices.append(.init(mark.name.isEmpty ? "Marker" : mark.name, "Marker", Self.format(mark.time)) { [weak self] in self?.visit(mark.time, nil) })
            }
        }
        return choices
    }

    private func visit(_ time: Time, _ id: EntityID?) {
        guard go(to: .edit) else { return }
        runtime.player.pause()
        if let id { timeline.select([id]); timeline.reveal([id]) }
        timeline.go(to: time)
        timeline.scrollToVisible(NSRect(x: timeline.x(time) - timeline.header, y: timeline.visibleRect.minY, width: timeline.header + 24, height: 1))
    }
}

extension Palette {
    static func shortcut(_ item: NSMenuItem) -> String {
        guard !item.keyEquivalent.isEmpty else { return "" }
        let m = item.keyEquivalentModifierMask
        let parts = [m.contains(.control) ? "ctrl" : nil, m.contains(.option) ? "alt" : nil,
                     m.contains(.shift) || item.keyEquivalent != item.keyEquivalent.lowercased() ? "shift" : nil,
                     m.contains(.command) ? "cmd" : nil, item.keyEquivalent]
        return AppDelegate.glyphs(parts.compactMap { $0 }.joined(separator: "+"))
    }
}
