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
        var names: Set<String> = []
        var isID: (String) -> Bool = { _ in false }

        init() {}

        init(tools: [Tool], settings: [String], isID: @escaping (String) -> Bool) {
            for t in tools {
                names.formUnion([t.name, t.name.replacingOccurrences(of: ".", with: "_")])
                // "speed" is a word of everyone; "gainDB" is not.
                names.formUnion(t.parameters.map(\.name).filter { $0 == "ids" || $0.contains(where: \.isUppercase) })
            }
            names.formUnion(settings.filter { $0.contains(".") })
            self.isID = isID
        }

        /// An id is a random one as the editor makes them, or one that this film has.
        func has(in said: String) -> Bool {
            if said.contains(" with id ") || said.range(of: #"\b(job_[0-9a-f]{8}|[a-z]+_[0-9a-f]{12})(?!\w|\.\w)"#, options: .regularExpression) != nil { return true }
            return said.split { !($0.isLetter || $0.isNumber || $0 == "_" || $0 == ".") }.contains {
                let word = $0.hasSuffix(".") ? String($0.dropLast()) : String($0)
                return names.contains(word) || isID(word)
            }
        }
    }

    /// What someone was doing, after "Couldn’t". Nil says nothing wrong, only less.
    static func doing(_ tool: String) -> String? {
        ["clip.freezeFrame": "freeze the frame", "clip.detachAudio": "extract the audio", "clip.setSpeed": "change the speed", "clip.nudge": "move the clips",
         "clip.duplicate": "duplicate the clips", "clip.remove": "delete the clips", "clip.add": "add the clip", "clip.move": "move the clips", "clip.setAnchor": "attach the clips",
         "clip.trim": "trim the clip", "clip.paste": "paste the clips", "clip.setTransform": "move the picture",
         "timeline.split": "split the clip", "timeline.deleteToEdge": "delete to the edge of the clip", "timeline.closeGaps": "close the gaps",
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
         "plan.attach": "attach the clips", "plan.move": "move the card", "plan.target": "change the length", "plan.update": "change the card", "layer.create": "add the layer", "cover.remove": "remove the cover",
         "history.undo": "undo", "history.redo": "redo", "history.revertTo": "go back to there", "mac.set": "save the Mac", "mac.remove": "remove the Mac",
         "settings.set": "change the setting", "keymap.set": "change the key",
         "look.assign": "change the look", "look.update": "change the look", "look.setLUT": "use that LUT", "look.saveProfile": "save the look", "look.loadProfile": "use that look"][tool]
    }

    /// What to say when `tool` failed with this message. A reason that someone
    /// can act on stays; what only an agent can use is left out, and waits in Details.
    static func failure(_ tool: String, _ said: String, code: EditorError.Code? = nil, paths: [String] = [], words: AgentWords = .init()) -> Line {
        let fallback = Line(text: doing(tool).map { "Couldn’t \($0)" } ?? "That didn’t work", hidden: true)
        let short = shortPaths(said.trimmingCharacters(in: .whitespacesAndNewlines), paths)
        switch code {
        case .locked where short.hasSuffix(" is open in another editor process"):
            return Line(text: sentence(short.replacingOccurrences(of: "another editor process", with: "another Bombilla")), hidden: false)
        case .locked where words.has(in: short): return Line(text: "This track is locked", hidden: false)
        case .staleRevision: return Line(text: "The film changed in the meantime. Try again", hidden: true)
        default: break
        }
        // A whole log is for Details, and so is what macOS writes for programmers.
        guard !short.contains("\n"), !short.contains("Error Domain=") else { return fallback }
        var kept = "", left = false
        for (joint, part) in clauses(short) {
            // What follows the reason may be the way out for an agent: another tool, or a parameter to pass.
            if words.has(in: part) || part.range(of: #"\b(pass|mode) "?[a-z]|[{\[]""#, options: .regularExpression) != nil {
                guard !kept.isEmpty else { return fallback }
                left = true
            } else {
                kept += (kept.isEmpty ? "" : joint) + part
            }
        }
        guard kept.count <= 160 else { return fallback }
        return Line(text: sentence(kept.replacingOccurrences(of: "cannot ", with: "can’t ")), hidden: left)
    }

    /// The parts of a message, each with what stood before it.
    private static func clauses(_ said: String) -> [(joint: String, part: String)] {
        var out: [(String, String)] = [], rest = said[...], joint = ""
        while let r = rest.range(of: #"; |\. (?=\p{Lu})"#, options: .regularExpression) {
            out.append((joint, String(rest[..<r.lowerBound])))
            (joint, rest) = (String(rest[r]), rest[r.upperBound...])
        }
        return out + [(joint, String(rest))]
    }

    /// Files and folders by their name: the whole path is long, and behind Details.
    private static func shortPaths(_ said: String, _ paths: [String]) -> String {
        var text = said
        for p in paths.filter({ $0.hasPrefix("/") && $0.count > 1 }).sorted(by: { $0.count > $1.count }) {
            text = text.replacingOccurrences(of: p, with: (p as NSString).lastPathComponent)
        }
        return text.replacingOccurrences(of: #"(?<![\w/:])/(?:[^/\s:;,]+/)+([^/\s:;,]+)"#, with: "$1", options: .regularExpression)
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
        let words = PlainWords.AgentWords(tools: runtime.tools + uiTools, settings: Array(runtime.editor.settings.current.kinds().keys)) { project?.containsID(EntityID($0)) == true }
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
