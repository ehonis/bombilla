import AppKit
import EditorCore
import EditorKit

extension Palette {
    final class Choice {
        var title: String
        let group: String
        var key: String
        var why: String?
        let tool: String?
        let run: @MainActor () -> Void

        init(_ title: String, _ group: String, _ key: String = "", why: String? = nil, tool: String? = nil, run: @escaping @MainActor () -> Void) {
            self.tool = tool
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
    private static func written(_ args: JSONValue) -> String {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return (try? e.encode(args)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// The actual menu items, including submenus and responder actions.
    func paletteChoices(keymap: Keymap? = nil, recentProjects: [String]? = nil) -> [Palette.Choice] {
        guard let app = NSApp.delegate as? AppDelegate else { return [] }
        var choices: [Palette.Choice] = []
        let bindings = (keymap ?? runtime.keymap.current).working
        var offered: [(String, JSONValue)] = []
        var titles: [String: Int] = [:], what: [String: String] = [:]
        /// The same command from two places is one row. Two commands with one title stay two.
        func command(_ choice: Palette.Choice, _ id: String? = nil) {
            var title = choice.title.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "…"))
            if let id, let other = what[title], other != id { title += " " + id }
            if let id { what[title] = what[title] ?? id }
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
            if keyTool(tool) == nil { return Self.noKey }
            if tool == "ui.place", args?["library"] == nil && args?["inspector"] == nil { return placeAvailable(args) ? nil : needProject }
            if let needProject { return needProject }
            if !keyCounts(tool) {
                return tool == "ui.addCard" || tool == "ui.moveCard" ? "Go to Plan first" : "Go to Edit first"
            }
            if tool.hasPrefix("player.") || ["ui.loop", "ui.followPlayhead", "ui.fullPicture"].contains(tool) { return hasClips ? nil : "Add a clip first" }
            if tool == "history.undo", !canUndo { return "Nothing to undo" }
            if tool == "history.redo", !canRedo { return "Nothing to redo" }
            if tool == "ui.select", args?["ids"] == .string("$all"), !hasClips { return "Add a clip first" }
            if tool == "ui.paste" { return paste }
            if ["timeline.deleteToEdge", "clip.freezeFrame", "timeline.closeGaps", "audio.applySilenceCuts", "audio.normalize"].contains(tool), !hasClips { return "Add a clip first" }
            if tool == "ui.split", let project {
                return Blade.atPlayhead(runtime.player.currentTime.snapped(to: project.settings.frameRate), selection: timeline.selection, all: args?["all"] == .bool(true), in: project).why
            }
            if tool == "ui.select", args?["ids"] == .string("$later"), let project {
                return Blade.later(runtime.player.currentTime, in: project).isEmpty ? "No clip starts after the playhead" : nil
            }
            if tool == "timeline.deleteToEdge", let project, let side = args?["side"]?.stringValue.flatMap(DeleteToClipEdge.Side.init) {
                return Blade.toEdge(runtime.player.currentTime.snapped(to: project.settings.frameRate), side, selection: timeline.selection, in: project).why
            }
            if tool == "ui.deleteRange" || tool == "ui.mark" && args?["clear"] == .bool(true) {
                return timeline.markedRange == nil ? "Mark a range first" : nil
            }
            if tool == "clip.remove", timeline.pickedGap != nil || timeline.markedRange != nil { return nil }
            if args?["ids"] == .string("$selection") || ["ui.copy", "ui.duplicate"].contains(tool) { return pick }
            if tool == "ui.select", args?["ids"] == .array([]), timeline.markedRange == nil, timeline.pickedGap == nil { return pick }
            return nil
        }

        func send(_ action: Selector, _ item: NSMenuItem) {
            // The project can change while the palette is open.
            guard app.enabled(item) else { return }
            NSApp.sendAction(action, to: item.target, from: item)
        }

        func add(_ name: String, _ group: String, _ tool: String, _ args: JSONValue?, item: NSMenuItem? = nil) {
            // A binding is data, possibly supplied by an agent. Never offer
            // the send tool or any way to change posting permissions.
            let nameForTool = tool.lowercased().replacingOccurrences(of: "_", with: ".")
            guard !nameForTool.hasPrefix("post."), nameForTool != "ui.key",
                  !(nameForTool.hasPrefix("ui.") && nameForTool.hasSuffix("test")) else { return }
            let arguments = args ?? .object([:])
            if item == nil, offered.contains(where: { $0 == nameForTool && $1 == arguments }) { return }
            offered.append((nameForTool, arguments))
            let id = nameForTool + " " + Self.written(arguments)
            let matches = bindings.filter { $0.tool == tool && ($0.args ?? .object([:])) == arguments }
            used.formUnion(matches.map(\.key))
            // The key that changes between the two stands on the one it turns on.
            if tool == "ui.landing" { used.formUnion(bindings.filter { $0.tool == tool && $0.args == nil }.map(\.key)) }
            if let item, let action = item.action {
                let enabled = app.enabled(item)
                let why = enabled ? nil : reason(tool, args) ?? "Unavailable in this view"
                // A menu shows one key. Keep the others searchable too,
                // except when the command yielded its key in this place.
                let key = KeyChord.glyphs(of: item)
                let keys = key.map { first in
                    ([first] + matches.map { AppDelegate.glyphs($0.key) }.filter { $0 != first }).joined(separator: "  ")
                } ?? ""
                command(.init(item.title, group, keys, why: why, tool: tool) {
                    send(action, item)
                }, id)
            } else {
                let keys = matches.map { AppDelegate.glyphs($0.key) }.joined(separator: "  ")
                command(.init(name, group, keys, why: reason(tool, args)) { [weak self] in self?.runKey(.init("", tool, args)) }, id)
            }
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
                let key = KeyChord.glyphs(of: item) ?? ""
                var why: String?
                if !app.enabled(item) {
                    switch action {
                    case #selector(NSText.cut(_:)): why = needProject ?? pick ?? "Go to Edit first"
                    case #selector(AppDelegate.cancelExport(_:)): why = "No export running"
                    case #selector(AppDelegate.saveFrame(_:)): why = needProject ?? "Add a clip first"
                    case #selector(AppDelegate.compareVersions(_:)): why = needProject ?? "Make a second version first"
                    default: why = needProject ?? "Unavailable in this view"
                    }
                }
                command(.init(item.title, group, key, why: why) { send(action, item) }, NSStringFromSelector(action) + ((item.representedObject as? String) ?? ""))
            }
        }

        for top in NSApp.mainMenu?.items ?? [] {
            if let menu = top.submenu { app.menuNeedsUpdate(menu); visit(menu, top.title) }
        }
        for b in bindings where !used.contains(b.key) {
            // A tool without a name of ours says what it is called with.
            let name = ShortcutsWindow.words(b, entries: app.entries)
                ?? ([b.tool] + (b.args?.objectValue ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key) \(SettingsWindow.text($0.value))" }).joined(separator: " ")
            if choices.contains(where: { $0.title == name && $0.key == AppDelegate.glyphs(b.key) }) { continue }
            add(name, ShortcutsWindow.group(b.tool), b.tool, b.args)
        }
        for place in places {
            for tab in place.tabs {
                command(.init(tab, place.name.title, why: place.needsProject ? needProject : nil) { [weak self] in self?.go(to: place.name, tab: tab) })
            }
        }
        for path in recentProjects ?? runtime.editor.settings.current.recentProjects where FileManager.default.fileExists(atPath: path) {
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
