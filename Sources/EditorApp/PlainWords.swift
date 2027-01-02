import AppKit
import EditorCore
import EditorKit

/// What went wrong, as a person reads it. Agents get the message as it is:
/// it is written for them, and may name a tool, a parameter or an id.
enum PlainWords {
    /// The message with a capital and without the full stop.
    static func sentence(_ error: Error) -> String { sentence(message(error)) }

    static func sentence(_ said: String) -> String {
        let text = said.trimmingCharacters(in: .whitespacesAndNewlines)
        return (text.hasSuffix(".") && !text.hasSuffix("..") ? String(text.dropLast()) : text).capitalizedFirst
    }

    static func message(_ error: Error) -> String { (error as? EditorError)?.message ?? error.localizedDescription }

    /// Whether only an agent can do something with it: an id, a tool or a dotted name, JSON.
    static func isForAgents(_ said: String) -> Bool {
        [#"\b(clip|track|asset|media|marker|card|comment|version|look|layer|cover|effect|job|project|note|mask)_[0-9A-Za-z]{3,}"#, #"\b[a-z]+[._][a-z]+[A-Z][A-Za-z]*\b"#, #"\b(ui|clip|track|media|timeline|player|project|marker|version|look|layer|effect|audio|export|plan|settings|keymap|footage|history|batch|comment|transcript|notes|post|mac|cover|mask)\.[a-z]+"#, #"[{\[]""#, #"\b[a-z]+([A-Z][a-z]+)+\b(?= (must|is|needs|and))"#]
            .contains { said.range(of: $0, options: .regularExpression) != nil }
    }

    /// What someone was doing, after "Couldn’t". Nil says nothing wrong, only less.
    static func doing(_ tool: String) -> String? {
        ["clip.freezeFrame": "freeze the frame", "clip.detachAudio": "extract the audio", "clip.setSpeed": "change the speed", "clip.nudge": "move the clips",
         "clip.duplicate": "duplicate the clips", "clip.remove": "delete the clips", "clip.add": "add the clip", "clip.move": "move the clips", "clip.setAnchor": "attach the clips",
         "timeline.split": "split the clip", "timeline.deleteToEdge": "delete to the edge of the clip", "timeline.closeGaps": "close the gaps",
         "marker.add": "add the marker", "marker.set": "rename the marker", "marker.remove": "remove the marker", "comment.add": "add the comment",
         "track.add": "add the track", "track.set": "change the track", "track.remove": "remove the track", "track.reorder": "move the track",
         "version.add": "add the version", "version.compare": "compare the versions", "audio.applySilenceCuts": "remove the pauses", "audio.normalize": "normalize the sound",
         "audio.record": "record", "player.seek": "go there", "player.step": "go there", "player.jump": "go there", "player.toggle": "play", "player.shuttle": "play",
         "project.open": "open the project", "project.create": "make the project", "project.close": "close the project", "project.setSettings": "change the project",
         "project.setAccent": "change the accent color", "export.file": "export", "export.still": "save the frame", "export.verify": "check the file", "export.savePreset": "save the preset",
         "export.clearCache": "clear the export cache", "media.import": "import the files", "media.setInput": "change how the footage is read",
         "footage.makePreviews": "make the previews", "footage.copy": "copy the footage", "footage.find": "look for the files", "transcript.import": "import the words",
         "plan.attach": "attach the clips", "plan.move": "move the card", "plan.target": "change the length", "layer.create": "add the layer", "cover.remove": "remove the cover",
         "history.undo": "undo", "history.redo": "redo", "history.revertTo": "go back to there", "mac.set": "save the Mac", "mac.remove": "remove the Mac",
         "look.assign": "change the look", "look.update": "change the look", "look.setLUT": "use that LUT", "look.saveProfile": "save the look", "look.loadProfile": "use that look"][tool]
    }

    /// The line to show, and whether the message itself has to be asked for.
    static func failure(_ tool: String, _ said: String) -> (text: String, hidden: Bool) {
        guard isForAgents(said) else { return (sentence(said), false) }
        return (doing(tool).map { "Couldn’t \($0)" } ?? "That didn’t work", true)
    }
}

extension MainWindowController {
    /// Says that a tool the person used failed, in words of theirs. What was
    /// written for agents is one click away.
    func sayFailure(_ tool: String, _ message: String) {
        let f = PlainWords.failure(tool, message)
        if f.hidden { show(f.text, details: message) } else { show(f.text) }
        NSSound.beep()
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
