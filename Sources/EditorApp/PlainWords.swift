import AppKit
import EditorCore
import EditorKit

/// What went wrong, as a person reads it. Agents get the message as it is:
/// it is written for them, and may name a tool, a parameter or an id.
enum PlainWords {
    /// The line to say. `hidden`: it leaves something out that Details has.
    struct Line: Equatable { var text: String, hidden: Bool }

    /// The message with a capital and without the full stop.
    static func sentence(_ error: Error) -> String { sentence(message(error)) }

    static func sentence(_ said: String) -> String {
        let text = said.trimmingCharacters(in: .whitespacesAndNewlines)
        return (text.hasSuffix(".") && !text.hasSuffix("..") ? String(text.dropLast()) : text).capitalizedFirst
    }

    static func message(_ error: Error) -> String { (error as? EditorError)?.message ?? error.localizedDescription }

    /// What only an agent can do something with: the names of the tools, their
    /// parameters and the settings as they are registered, and the ids of this film.
    struct AgentWords {
        /// The token is a setting that the settings keep to themselves.
        private var names = Set(actions.keys).union(["ids", "mcp.token", "settings.mcp.token"])
        /// Parameters that are words of everyone ("speed", "to"), and the values they take.
        private var plain: [String: Set<String>] = [:]
        private var isID: (String) -> Bool = { _ in false }
        private var isTrack: (String) -> Bool = { _ in false }

        init() {}

        init(tools: [Tool], settings: [String], isID: @escaping (String) -> Bool, isTrack: @escaping (String) -> Bool) {
            for t in tools {
                names.formUnion([t.name, t.name.replacingOccurrences(of: ".", with: "_")])
                for p in t.parameters {
                    var takes: Set<String> = []
                    if case .oneOf(let all) = p.kind { takes.formUnion(all) }
                    if case .boolean = p.kind { takes.formUnion(["true", "false"]) }
                    names.formUnion((takes + [p.name]).filter(Self.isCode))
                    plain[p.name, default: []].formUnion(takes)
                }
            }
            for key in settings {
                let steps = key.split(separator: ".")
                for n in 1...max(1, steps.count) {
                    let name = steps.prefix(n).joined(separator: ".")
                    names.formUnion([name, "settings." + name].filter(Self.isCode))
                }
            }
            (self.isID, self.isTrack) = (isID, isTrack)
        }

        /// "speed" is a word of everyone; "gainDB", "clip_add" and "timeline.snap" are not.
        private static func isCode(_ word: String) -> Bool {
            word.contains { $0 == "_" || $0 == "." } || word.first?.isLowercase == true && word.contains(where: \.isUppercase)
        }

        /// What can be read as a word or a number is never taken for an id, whatever this film has.
        private func isKnown(_ word: String) -> Bool {
            (word.contains("_") || word.contains(where: \.isNumber) && word.contains(where: \.isLetter)) && isID(word)
        }

        private static func words(_ said: String) -> [String] {
            said.split { !($0.isLetter || $0.isNumber || "_.-:".contains($0)) }.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".-:")) }
        }

        func has(in said: String) -> Bool {
            if [" with id ", "{\"", "[\""].contains(where: said.contains) || said.range(of: #"\b(job_[0-9a-f]{8}|[a-z]+_[0-9a-f]{12})(?!\w|\.\w)"#, options: .regularExpression) != nil { return true }
            return Self.words(said).contains { names.contains($0) || isKnown($0) } || passes(said)
        }

        /// A plain word is a parameter in three shapes only. Anything else is ordinary English:
        /// "no export preset YouTube to start from" is for the person, though "to" takes "start".
        /// A message for agents that fits none of them is written anew, not given a fourth.
        private func passes(_ said: String) -> Bool {
            func takes(_ name: Substring, _ value: Substring) -> Bool { plain[String(name)]?.contains(value.trimmingCharacters(in: CharacterSet(charactersIn: ".:-"))) == true }
            // pass overwrite …
            if let m = said.prefixMatch(of: #/[Pp]ass (\w+)/#), plain[String(m.1)] != nil { return true }
            // mode is makeRoom, container must be one of mp4 …
            return said.matches(of: #/\b(\w+) (?:is|must be) (?:one of )?"?([\w.:\-]+)/#).contains { takes($0.1, $0.2) }
                // mode "push"
                || said.matches(of: #/\b(\w+) "([^"]*)"/#).contains { takes($0.1, $0.2) }
        }

        /// A track without a name is called by its id.
        func track(in said: String) -> String {
            guard let r = said.range(of: #"^(track )?\S+ is locked"#, options: .regularExpression), let id = said[r].split(separator: " ").dropLast(2).last.map(String.init),
                  id.hasPrefix("track_") || isTrack(id) else { return said }
            return said.replacingCharacters(in: r, with: "this track is locked")
        }
    }

    /// What someone was doing, after "Couldn’t". Nil says nothing wrong, only less.
    static func doing(_ tool: String) -> String? { actions[tool] }

    private static let actions =
        ["clip.freezeFrame": "freeze the frame", "clip.detachAudio": "extract the audio", "clip.setSpeed": "change the speed", "clip.nudge": "move the clips",
         "clip.duplicate": "duplicate the clips", "clip.remove": "delete the clips", "clip.add": "add the clip", "clip.move": "move the clips", "clip.setAnchor": "attach the clips",
         "clip.trim": "trim the clip", "clip.paste": "paste the clips", "clip.setTransform": "move the picture",
         "timeline.split": "split the clip", "timeline.deleteToEdge": "delete to the edge of the clip", "timeline.closeGaps": "close the gaps",
         "ui.split": "split the clips", "ui.paste": "paste the clips", "ui.duplicate": "duplicate the clips", "ui.nudge": "move the clips",
         "ui.deleteToEdge": "delete to the edge of the clip", "ui.deleteRange": "cut the marked range",
         "marker.add": "add the marker", "marker.set": "rename the marker", "marker.remove": "remove the marker", "comment.add": "add the comment", "comment.reply": "add the reply",
         "track.add": "add the track", "track.set": "change the track", "track.remove": "remove the track", "track.reorder": "move the track",
         "version.add": "add the version", "version.compare": "compare the versions", "audio.applySilenceCuts": "remove the pauses", "audio.normalize": "normalize the sound",
         "audio.record": "record", "player.seek": "go there", "player.step": "go there", "player.jump": "go there", "player.toggle": "play", "player.shuttle": "play",
         "project.open": "open the project", "project.create": "make the project", "project.close": "close the project", "project.setSettings": "change the project",
         "project.setAccent": "change the accent color", "export.file": "export", "export.still": "save the frame", "export.verify": "check the file", "export.savePreset": "save the preset",
         "export.clearCache": "clear the export cache", "media.import": "import the files", "media.setInput": "change how the footage is read",
         "footage.makePreviews": "make the previews", "footage.copy": "copy the footage", "footage.find": "look for the files", "footage.import": "import the files",
         "transcript.import": "import the words", "transcript.get": "show the words", "transcript.find": "search the words", "transcript.remove": "remove the words",
         "notes.list": "show the notes", "notes.read": "open the note", "notes.find": "search the notes",
         "plan.attach": "attach the clips", "plan.move": "move the card", "plan.target": "change the length", "plan.update": "change the card", "layer.create": "add the layer", "layer.write": "save the layer", "code.allow": "allow the code", "cover.remove": "remove the cover",
         "history.undo": "undo", "history.redo": "redo", "history.revertTo": "go back to there", "mac.set": "save the Mac", "mac.remove": "remove the Mac",
         "settings.set": "change the setting", "keymap.set": "change the key",
         "ui.copyGrade": "copy the grade", "ui.pasteGrade": "paste the grade", "look.duplicate": "copy the look",
         "look.assign": "change the look", "look.update": "change the look", "look.setLUT": "use that LUT", "look.saveProfile": "save the look", "look.loadProfile": "use that look"]

    /// The most that the line holds.
    private static let most = 160

    /// What to say when `tool` failed with this message. It is read part by part:
    /// a part with something for agents in it goes, every other part stays.
    /// "Couldn’t …" is only for when nothing stays. Details has whatever the line
    /// leaves out or says in other words.
    static func failure(_ tool: String, _ said: String, code: EditorError.Code? = nil, paths: [String] = [], words: AgentWords = .init()) -> Line {
        if code == .staleRevision { return Line(text: "The film changed in the meantime. Try again", hidden: true) }
        let whole = said.trimmingCharacters(in: .whitespacesAndNewlines)
        // Which one of several commands it was is for agents, and stands before everything else.
        let said = whole.replacing(#/^command \d+ \([^)]*\): /#, with: "")
        // A log, and what macOS writes for programmers, come after the sentence.
        var text = [said.range(of: "\n"), said.range(of: "Error Domain=")].compactMap { $0?.lowerBound }.min().map { said[..<$0].trimmingCharacters(in: CharacterSet(charactersIn: " :(\r")) } ?? said
        text = outsideQuotes(text) { shortPaths($0, paths) }
        if code == .locked { text = text.replacingOccurrences(of: " in another editor process", with: " in another Bombilla") }
        var parts = clauses(text).compactMap { joint, part -> (joint: String, text: String)? in
            guard words.has(in: part) else { return (joint, part) }
            let bare = words.track(in: withoutAsides(part, words.has))
            if !words.has(in: bare) { return (joint, bare) }
            // "clip clip_…: 5 s is too long" is about the clip; what is wrong with it stands behind.
            guard let colon = bare.range(of: ": "), !words.has(in: String(bare[colon.upperBound...])) else { return nil }
            return (joint, String(bare[colon.upperBound...]))
        }
        guard !parts.isEmpty else { return Line(text: doing(tool).map { "Couldn’t \($0)" } ?? "That didn’t work", hidden: true) }
        func line() -> String { parts[0].text + parts.dropFirst().map { $0.joint + $0.text }.joined() }
        // What to do comes last in a message, so a long one gives up its asides first, then its start.
        if line().count > most { parts = parts.map { ($0.joint, withoutAsides($0.text) { _ in true }) } }
        while line().count > most, parts.count > 1 { parts.removeFirst() }
        var kept = line()
        if kept.count > most {
            // Cut between two words, unless one word is most of it.
            let start = kept.prefix(most - 1), space = start.lastIndex(of: " ") ?? start.startIndex
            kept = start[..<(start.distance(from: start.startIndex, to: space) > most / 2 ? space : start.endIndex)] + "…"
        }
        return Line(text: sentence(outsideQuotes(kept) { $0.replacing(#/\b([Cc])annot\b/#) { "\($0.1)an’t" } }), hidden: kept != whole)
    }

    /// The names of files and everything else in quotes: never changed, and never cut.
    private static func quotes(_ said: String) -> [Range<String.Index>] { said.ranges(of: #/"[^"]*"|“[^”]*”/#) }

    private static func outsideQuotes(_ said: String, _ change: (String) -> String) -> String {
        var out = "", at = said.startIndex
        for q in quotes(said) {
            out += change(String(said[at..<q.lowerBound])) + said[q]
            at = q.upperBound
        }
        return out + change(String(said[at...]))
    }

    /// The parts of a message, each with what stood before it.
    private static func clauses(_ said: String) -> [(joint: String, part: String)] {
        let quoted = quotes(said)
        var out: [(String, String)] = [], at = said.startIndex, joint = ""
        for r in said.ranges(of: #/; |\. (?=\p{Lu})/#) where !quoted.contains(where: { $0.overlaps(r) }) {
            out.append((joint, String(said[at..<r.lowerBound])))
            (joint, at) = (String(said[r]), r.upperBound)
        }
        return out + [(joint, String(said[at...]))]
    }

    /// Without what stands in brackets, where `goes` says so.
    private static func withoutAsides(_ part: String, _ goes: (String) -> Bool) -> String {
        part.replacing(#/ \(([^()]*)\)(?=$|[\s,;:])/#) { goes(String($0.1)) ? "" : String($0.0) }
    }

    /// Files and folders by their name: the whole path is long. A path ends where nobody
    /// can tell, for a folder may be called "My Drive", so one is only cut when its last
    /// "/" is sure to be its own: no "/" follows after the first space, or after a path we know.
    private static func shortPaths(_ said: String, _ paths: [String]) -> String {
        let starts = said.indices.filter { i in
            let next = said.index(after: i)
            return said[i] == "/" && (i == said.startIndex || " (".contains(said[said.index(before: i)])) && next < said.endIndex && !" /,;:)".contains(said[next])
        }
        guard let first = starts.first else { return said }
        var out = String(said[..<first])
        for (i, start) in starts.enumerated() {
            let piece = said[start..<(i + 1 < starts.count ? starts[i + 1] : said.endIndex)]
            let known = paths.filter { $0.count > 1 && piece.hasPrefix($0) }.max { $0.count < $1.count } ?? ""
            let rest = piece.dropFirst(known.count), end = rest.firstIndex { " ,;:)".contains($0) } ?? rest.endIndex
            if !rest[end...].contains("/"), let slash = piece[..<end].lastIndex(of: "/"), slash != piece.startIndex, piece.index(after: slash) < end {
                out += piece[piece.index(after: slash)...]
            } else {
                out += piece
            }
        }
        return out
    }
}

extension JSONValue {
    /// Every text in it, however deep.
    fileprivate var texts: [String] {
        switch self {
        case .string(let s): [s]
        case .array(let a): a.flatMap(\.texts)
        case .object(let o): o.values.flatMap(\.texts)
        default: []
        }
    }
}

extension MainWindowController {
    /// What to say about an error, in words for people.
    func plain(_ tool: String, _ error: Error, _ args: JSONValue? = nil) -> PlainWords.Line {
        plain(tool, PlainWords.message(error), code: (error as? EditorError)?.code, args)
    }

    func plain(_ tool: String, _ message: String, code: EditorError.Code? = nil, _ args: JSONValue? = nil) -> PlainWords.Line {
        let project = project
        let words = PlainWords.AgentWords(tools: runtime.tools + uiTools, settings: Array(runtime.editor.settings.current.kinds().keys),
                                          isID: { project?.containsID(EntityID($0)) == true }, isTrack: { id in project?.tracks.contains { $0.id.raw == id } == true })
        return PlainWords.failure(tool, message, code: code, paths: (args?.texts ?? []) + [window?.representedURL?.path ?? ""], words: words)
    }

    /// Says that something the person did failed, in words of theirs. What was
    /// written for agents is one click away.
    func sayFailure(_ tool: String, _ error: Error, _ args: JSONValue? = nil) {
        say(plain(tool, error, args), PlainWords.message(error))
        NSSound.beep()
    }

    func say(_ line: PlainWords.Line, _ message: String) {
        if line.hidden { show(line.text, details: message) } else { show(line.text) }
    }

    /// A line whose whole story is behind Details.
    func show(_ text: String, details: String) {
        show(text, button: ("Details", { [weak self] in
            let a = NSAlert()
            a.messageText = text
            a.informativeText = details
            a.addButton(withTitle: "OK")
            Task { _ = await Sheets.run(a, on: self?.window) }
        }))
    }
}
