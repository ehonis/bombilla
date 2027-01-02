import EditorCore
import Foundation

/// Key bindings as data. Each binding runs a tool, the same tools agents call,
/// so a key can do nothing a tool cannot. Arguments may use placeholders:
/// `$playhead` (the playhead time) and `$selection` (selected clip ids).
public struct Keymap: Codable, Equatable, Sendable {
    public struct Binding: Codable, Equatable, Sendable {
        /// For example "space", "cmd+b", "q", "shift+left", "cmd+shift+z".
        public var key: String
        public var tool: String
        public var args: JSONValue?

        public init(_ key: String, _ tool: String, _ args: JSONValue? = nil) {
            self.key = key
            self.tool = tool
            self.args = args
        }
    }

    public var name: String
    public var bindings: [Binding]
    /// Its file was written since there are places, so one that is not in it was taken out.
    var knowsPlaces: Bool?
    /// The same for the in and out marks.
    var knowsMarks: Bool?
    var knowsPlayback: Bool?
    var knowsCards: Bool?
    var knowsAllTracks: Bool?
    var knowsGrades: Bool?

    public init(name: String, bindings: [Binding]) {
        self.name = name
        self.bindings = bindings
    }

    /// CapCut's standard keys for the actions this editor has.
    public static let capcut = Keymap(name: "capcut", bindings: [
        Binding("space", "player.toggle"),
        Binding("cmd+b", "ui.split"),
        Binding("a", "ui.tool", .object(["tool": .string("select")])),
        Binding("b", "ui.tool", .object(["tool": .string("blade")])),
        Binding("q", "timeline.deleteToEdge", .object(["time": .string("$playhead"), "side": .string("left")])),
        Binding("w", "timeline.deleteToEdge", .object(["time": .string("$playhead"), "side": .string("right")])),
        Binding("left", "player.step", .object(["frames": .number(-1)])),
        Binding("right", "player.step", .object(["frames": .number(1)])),
        Binding("shift+left", "player.step", .object(["frames": .number(-10)])),
        Binding("shift+right", "player.step", .object(["frames": .number(10)])),
        Binding("up", "player.jump", .object(["to": .string("previousEdge")])),
        Binding("down", "player.jump", .object(["to": .string("nextEdge")])),
        Binding("home", "player.jump", .object(["to": .string("start")])),
        Binding("end", "player.jump", .object(["to": .string("end")])),
        // Page Up / Page Down (fn+↑ / fn+↓) and Return: the edges of clips,
        // as CapCut's Page Up and Edits' Return take you to a clip's start.
        Binding("pageup", "player.jump", .object(["to": .string("previousEdge")])),
        Binding("pagedown", "player.jump", .object(["to": .string("nextEdge")])),
        Binding("return", "player.jump", .object(["to": .string("previousEdge")])),
        Binding("delete", "clip.remove", .object(["ids": .string("$selection")])),
        Binding("forwarddelete", "clip.remove", .object(["ids": .string("$selection")])),
        Binding("cmd+z", "history.undo", .object(["whole": .bool(true)])),
        Binding("cmd+shift+z", "history.redo", .object(["whole": .bool(true)])),
        Binding("cmd+c", "ui.copy"),
        Binding("cmd+v", "ui.paste"),
        Binding("cmd+d", "ui.duplicate"),
        Binding("cmd+a", "ui.select", .object(["ids": .string("$all")])),
        Binding("escape", "ui.select", .object(["ids": .array([])])),
        Binding("m", "marker.add", .object(["time": .string("$playhead")])),
        Binding("shift+m", "ui.comment"),
        Binding("cmd+l", "ui.loop"),
        Binding("n", "ui.snap"),
        Binding("g", "ui.landing"),
        Binding("r", "audio.record", .object(["action": .string("toggle")])),
        Binding("cmd+=", "ui.zoom", .object(["to": .string("in")])),
        Binding("cmd+-", "ui.zoom", .object(["to": .string("out")])),
        Binding("shift+z", "ui.zoom", .object(["to": .string("fit")])),
        Binding(",", "clip.nudge", .object(["ids": .string("$selection"), "frames": .number(-1)])),
        Binding(".", "clip.nudge", .object(["ids": .string("$selection"), "frames": .number(1)])),
    ] + marks + places + playback + cards + allTracks + grades)

    static let playback = [
        Binding("j", "player.shuttle", .object(["action": .string("reverse")])),
        Binding("k", "player.shuttle", .object(["action": .string("stop")])),
        Binding("l", "player.shuttle", .object(["action": .string("forward")])),
        Binding("shift+cmd+f", "ui.fullPicture"),
    ]

    static let cards = [
        Binding("cmd+n", "ui.addCard"),
        Binding("alt+cmd+left", "ui.moveCard", .object(["by": .number(-1)])),
        Binding("alt+cmd+right", "ui.moveCard", .object(["by": .number(1)])),
    ]

    static let allTracks = [
        Binding("shift+cmd+b", "ui.split", .object(["all": .bool(true)])),
        Binding("alt+cmd+a", "ui.select", .object(["ids": .string("$later")])),
    ]

    static let grades = [Binding("alt+cmd+c", "ui.copyGrade"), Binding("alt+cmd+v", "ui.pasteGrade")]

    static let marks = [
        Binding("i", "ui.mark", .object(["in": .string("$playhead")])),
        Binding("o", "ui.mark", .object(["out": .string("$playhead")])),
        Binding("alt+x", "ui.mark", .object(["clear": .bool(true)])),
    ]

    /// The way to the places of the window, and Edit's side panes.
    static let places = ["plan", "footage", "edit", "color", "share"].enumerated().map { Binding("cmd+\($0.offset + 1)", "ui.place", .object(["place": .string($0.element)])) } + [
        Binding("alt+cmd+[", "ui.place", .object(["place": .string("edit"), "library": .string("toggle")])),
        Binding("alt+cmd+]", "ui.place", .object(["place": .string("edit"), "inspector": .string("toggle")])),
    ]

    /// Add each new group to older keymaps once, only where the keys are free.
    var broughtUpToDate: Keymap {
        var k = self
        func has(_ tool: String) -> Bool { bindings.contains { $0.tool == tool } }
        let groups = [(knowsPlaces, has("ui.place"), Self.places), (knowsMarks, has("ui.mark"), Self.marks),
                      (knowsPlayback, has("player.shuttle"), Self.playback), (knowsCards, has("ui.addCard"), Self.cards),
                      (knowsGrades, has("ui.copyGrade"), Self.grades),
                      // Their tools had other keys before.
                      (knowsAllTracks, Self.allTracks.contains(where: bindings.contains), Self.allTracks)]
        for (knows, there, new) in groups where knows != true && !there {
            let taken = Set(k.bindings.map { Self.normalize($0.key) })
            k.bindings += new.filter { !taken.contains(Self.normalize($0.key)) }
        }
        return k
    }

    /// Puts the playhead and selection into a binding's arguments.
    /// `$selectedTracks` becomes the tracks of the selected clips; with
    /// nothing selected the argument is left out, so the tool's default applies.
    public func arguments(for b: Binding, playhead: Time, selection: [EntityID], selectedTracks: [EntityID] = []) -> JSONValue {
        func fill(_ v: JSONValue) -> JSONValue {
            switch v {
            case .string("$playhead"): .number(playhead.seconds)
            case .string("$selection"): .array(selection.map { .string($0.raw) })
            case .string("$selectedTracks"): .array(selectedTracks.map { .string($0.raw) })
            case .object(let o): .object(o.filter { !($0.value == .string("$selectedTracks") && selectedTracks.isEmpty) }.mapValues(fill))
            case .array(let a): .array(a.map(fill))
            default: v
            }
        }
        return fill(b.args ?? .object([:]))
    }

    /// Normalizes a key string: lower case, modifiers in a fixed order.
    public static func normalize(_ key: String) -> String {
        let parts = key.lowercased().split(separator: "+").map(String.init)
        guard let last = parts.last else { return key }
        let order = ["ctrl", "alt", "shift", "cmd"]
        let mods = Set(parts.dropLast().map { $0 == "option" ? "alt" : $0 == "command" ? "cmd" : $0 == "control" ? "ctrl" : $0 })
        return (order.filter(mods.contains) + [last]).joined(separator: "+")
    }
}

// MARK: keys that work

extension Keymap {
    /// Keys of the Mac itself and of the text someone types: they stay with
    /// their menu item, whatever a keymap says.
    public static let reserved = [
        "cmd+q": "Quit Bombilla", "cmd+h": "Hide Bombilla", "cmd+,": "Settings",
        "cmd+z": "Undo", "cmd+x": "Cut", "cmd+c": "Copy", "cmd+v": "Paste", "cmd+a": "Select All",
    ]

    /// The keys that have a name; every other key is written as its character.
    static let named = ["space", "left", "right", "up", "down", "home", "end", "pageup", "pagedown", "delete", "forwarddelete", "return", "escape"]

    /// Whether pressing `key` can ever be seen: modifiers, then one named key or one character.
    static func isKey(_ key: String) -> Bool {
        let parts = key.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        let mods: Set = ["ctrl", "control", "alt", "option", "shift", "cmd", "command"]
        guard let last = parts.last, parts.dropLast().allSatisfy(mods.contains) else { return false }
        return named.contains(last) || (last.count == 1 && last.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil)
    }

    /// The one rule for what a key may run: the tool's own name, also when it was written
    /// the way MCP does (`clip_setSpeed`), or nil when no key runs it. `names` are the
    /// editor's tools. ui.* tools belong to the app window (bombilla has none to act on).
    /// Posting, and the tools that change the keys themselves, are not among them.
    public static func tool(_ written: String, among names: Set<String>) -> String? {
        let name = written.contains(".") ? written : written.replacingOccurrences(of: "_", with: ".", options: [], range: written.range(of: "_"))
        return names.contains(name) || name.hasPrefix("ui.") ? name : nil
    }

    private static func usual(_ key: String) -> Binding? { capcut.bindings.first { $0.key == key } }

    /// Why `key` cannot run `tool` (nil: be free again), or nil when it can.
    func refusal(_ key: String, tool: String?, args: JSONValue?) -> String? {
        let k = Self.normalize(key)
        if tool != nil, !Self.isKey(key) {
            return "\"\(key)\" is not a key. Write modifiers (cmd, shift, alt, ctrl), then one character or one of \(Self.named.joined(separator: ", ")): \"q\", \"shift+left\", \"cmd+b\", and \"cmd+=\" for the key with + on it"
        }
        guard let item = Self.reserved[k] else { return nil }
        let usual = Self.usual(k)
        // Taking away a binding an older version let through is fine.
        guard let tool else { return bindings.contains { Self.normalize($0.key) == k && $0 == usual } ? "\(k) stays with \(item)" : nil }
        return usual.map { $0.tool == tool && ($0.args ?? .object([:])) == (args ?? .object([:])) } == true ? nil : "\(k) is \(item) everywhere on the Mac, so it cannot run \(tool). Choose another key"
    }

    /// The bindings that count: a saved keymap may hold keys that cannot
    /// work, or have lost one that has to stay.
    public var working: [Binding] {
        let mine = bindings.filter { Self.isKey($0.key) && (Self.reserved[Self.normalize($0.key)] == nil || refusal($0.key, tool: $0.tool, args: $0.args) == nil) }
        let kept = Set(mine.map { Self.normalize($0.key) })
        return mine + Self.reserved.keys.sorted().filter { !kept.contains($0) }.compactMap(Self.usual)
    }

    /// The binding a key runs.
    public func binding(key: String) -> Binding? {
        let k = Self.normalize(key)
        guard Self.isKey(k) else { return nil }
        return bindings.first { Self.normalize($0.key) == k && refusal(k, tool: $0.tool, args: $0.args) == nil }
            ?? (Self.reserved[k] == nil ? nil : Self.usual(k))
    }

    /// A hand-edited file can spell the same key more than one way.
    public func displaced(by binding: Binding, at key: String?) throws -> [Binding] {
        guard bindings.contains(binding) else { throw EditorError.invalid("That shortcut has changed. Select it again.") }
        if let no = refusal(binding.key, tool: nil, args: nil) { throw EditorError.invalid(no) }
        return try key.map { try holders(of: $0, for: binding) } ?? []
    }

    /// Who has `key` now, before it goes to an action that has no key there yet.
    public func holders(of key: String, for binding: Binding) throws -> [Binding] {
        let target = Self.normalize(key)
        if let item = Self.reserved[target] { throw EditorError.invalid("That key stays with \(item). Choose another key.") }
        if let no = refusal(key, tool: binding.tool, args: binding.args) { throw EditorError.invalid(no) }
        return bindings.filter { Self.normalize($0.key) == target }
    }

    /// Whether a pressed key can be used: one with a name, or one that writes a character.
    public static func canBePressed(_ key: String) -> Bool {
        // The function keys write characters nobody can read.
        isKey(key) && !key.unicodeScalars.contains { (0xF700...0xF8FF).contains($0.value) }
    }

    /// The key of a tool with these arguments.
    public func key(for tool: String, _ args: JSONValue? = nil) -> String? {
        func matches(_ b: Binding) -> Bool { b.tool == tool && (b.args ?? .object([:])) == (args ?? .object([:])) }
        if let b = bindings.first(where: { matches($0) && refusal($0.key, tool: tool, args: args) == nil }) { return b.key }
        return Self.reserved.keys.sorted().compactMap(Self.usual).first(where: matches)?.key
    }
}

/// The active keymap: the user's `keymap.json` next to the settings file if
/// there is one, otherwise CapCut's keys.
public final class KeymapStore: @unchecked Sendable {
    public let url: URL
    private let lock = NSLock()
    private var cached: Keymap
    private var trial: Keymap?
    private var watchers: [UUID: AsyncStream<Keymap>.Continuation] = [:]

    public init(settings: UserSettingsStore) {
        url = settings.directory.appendingPathComponent("keymap.json")
        if let d = try? Data(contentsOf: url), let k = try? JSONDecoder().decode(Keymap.self, from: d) {
            cached = k.broughtUpToDate
        } else {
            cached = .capcut
        }
    }

    public var current: Keymap {
        lock.lock(); defer { lock.unlock() }
        return trial ?? cached
    }

    /// Lends out a keymap that is never written: while there is one, changes
    /// go to it and the person's file stays as it is. Nil gives theirs back.
    public func lend(_ k: Keymap?) {
        lock.withLock { trial = k }
        notify(current)
    }

    /// Yields the new keymap whenever `save` or `reset` changes it (by the
    /// person or by an agent over MCP).
    public func changes() -> AsyncStream<Keymap> {
        let id = UUID()
        let (stream, cont) = AsyncStream<Keymap>.makeStream(bufferingPolicy: .bufferingNewest(1))
        lock.lock()
        watchers[id] = cont
        lock.unlock()
        cont.onTermination = { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            self.watchers[id] = nil
            self.lock.unlock()
        }
        return stream
    }

    private func notify(_ k: Keymap) {
        lock.lock()
        let list = Array(watchers.values)
        lock.unlock()
        for c in list { c.yield(k) }
    }

    public func save(_ k: Keymap) throws {
        try update { $0 = k }
    }

    /// Recheck the row the person saw under the same lock that writes it.
    /// An agent can change either key while the question is open.
    public func replace(_ binding: Keymap.Binding, with key: String?, displacing shown: [Keymap.Binding] = []) throws {
        try update { map in
            guard try map.displaced(by: binding, at: key) == shown else {
                throw EditorError.invalid("The other shortcut changed. Check its action and try again.")
            }
            let old = Keymap.normalize(binding.key), new = key.map(Keymap.normalize)
            // The new key stands where the old one did, so the list keeps its order.
            let place = map.bindings.firstIndex(of: binding) ?? map.bindings.count
            if let new, map.bindings.indices.contains(place) { map.bindings[place] = .init(new, binding.tool, binding.args) }
            var at = -1
            map.bindings.removeAll {
                at += 1
                if new != nil, at == place { return false }
                let k = Keymap.normalize($0.key)
                // Another action on another spelling of the old key keeps it: nobody was asked about that one.
                return k == new || k == old && $0.tool == binding.tool && $0.args == binding.args
            }
            map.name = "custom"
        }
    }

    /// Gives an action one more key. `shown` is who loses it, as the person saw it.
    public func add(_ binding: Keymap.Binding, displacing shown: [Keymap.Binding] = []) throws {
        try update { map in
            guard try map.holders(of: binding.key, for: binding) == shown else {
                throw EditorError.invalid("The other shortcut changed. Check its action and try again.")
            }
            let new = Keymap.normalize(binding.key)
            let place = map.bindings.firstIndex { Keymap.normalize($0.key) == new }
            map.bindings.removeAll { Keymap.normalize($0.key) == new }
            map.bindings.insert(.init(new, binding.tool, binding.args), at: min(place ?? map.bindings.count, map.bindings.count))
            map.name = "custom"
        }
    }

    @discardableResult
    private func update(_ edit: (inout Keymap) throws -> Void) throws -> Keymap {
        let saved = try lock.withLock {
            var k = trial ?? cached
            try edit(&k)
            if trial != nil { trial = k; return k }
            (k.knowsPlaces, k.knowsMarks, k.knowsCards, k.knowsPlayback, k.knowsAllTracks, k.knowsGrades) = (true, true, true, true, true, true)
            try JSON.prettyEncoder.encode(k).write(to: url, options: .atomic)
            cached = k
            return k
        }
        notify(saved)
        return saved
    }

    public func reset(ifUnchanged expected: [Keymap.Binding]? = nil) throws {
        try lock.withLock {
            if let expected, (trial ?? cached).bindings != expected {
                throw EditorError.invalid("The shortcuts changed. Review them before restoring defaults.")
            }
            if trial != nil { trial = .capcut; return }
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            }
            cached = .capcut
        }
        notify(.capcut)
    }

    /// Tools to read and change the keymap.
    public func tools(validTools: @escaping @Sendable () -> Set<String>) -> [Tool] {
        [
            Tool("keymap.get", .read, "The active key bindings. Each runs a tool; $playhead, $selection, $selectedTracks, $copied (clips copied with Cmd+C) and $all fill in the playhead time, the selected clips, their tracks, the copied clips and every clip. ui.* tools act on the app window.") { [self] _, _ in
                try JSONValue(encoding: current)
            },
            Tool("keymap.set", .manage, "Bind a key to a tool, or remove a binding when tool is omitted. Saved to keymap.json next to the settings file. A menu item with the same key gives it up, except Quit, Hide, Settings, Undo, Cut, Copy, Paste and Select All, whose keys are refused.", [
                Parameter("key", .string, "For example \"cmd+b\", \"q\", \"shift+left\"", required: true),
                Parameter("tool", .string, "Tool name, for example timeline.split; omit to unbind"),
                Parameter("args", .object, "Fixed arguments; $playhead, $selection, $selectedTracks, $copied and $all are filled in"),
            ]) { [self] _, args in
                let written = try args.requiredString("key"), key = Keymap.normalize(written)
                let valid = validTools()
                let k = try update { k in
                    if let no = k.refusal(written, tool: try args.string("tool"), args: args.values["args"]) { throw EditorError.invalid(no, parameter: "key") }
                    k.bindings.removeAll { Keymap.normalize($0.key) == key }
                    if let tool = try args.string("tool") {
                        guard let name = Keymap.tool(tool, among: valid) else { throw EditorError.invalid("no tool \(tool) that a key can run", parameter: "tool") }
                        k.bindings.append(.init(key, name, args.values["args"]))
                    }
                    k.name = "custom"
                }
                return try JSONValue(encoding: k)
            },
            Tool("keymap.reset", .manage, "Go back to CapCut's keys; a custom keymap.json is moved to the Trash.") { [self] _, _ in
                try reset()
                return try JSONValue(encoding: current)
            },
        ]
    }
}
