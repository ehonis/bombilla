import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The words of a failure: what a person can act on stays, what was written for
/// an agent waits behind Details.
extension MainWindowController {
    func testWordsForPeople(_ app: AppDelegate, _ check: (String, Bool, String) -> Void) async throws {
        _ = await front(window)
        let clip = project?.tracks.flatMap(\.clips).first?.id.raw ?? "clip_1a2b3c4d5e6f"
        // A track called by a word, and one by what can only be an id.
        for id in ["music", "voice_over"] { _ = try await call("track.add", ["kind": .string("audio"), "id": .string(id)]) }
        _ = await until { self.project?.tracks.contains { $0.id == "voice_over" } == true }
        let day = "/Volumes/Trip/Day 1", details = true
        /// What failed, what was said about it, and the line; `details` when it leaves something out.
        let shown: [(String, String, EditorError.Code?, String, Bool)] = [
            ("media.import", "Can't read clip.mov", .io, "Can't read clip.mov", false),
            ("media.import", "iMovie.mov has no picture and no sound", .io, "iMovie.mov has no picture and no sound", false),
            ("media.import", "cannot read /Users/someone/Footage/plan.pdf", .io, "Can’t read plan.pdf", details),
            ("footage.copy", "\(day) has 12 GB free and the footage is 49 GB", .io, "Day 1 has 12 GB free and the footage is 49 GB", details),
            // A path is never cut in its middle.
            ("media.import", "Cannot open /Volumes/My Drive/Day 1/clip.mov: permission denied", .io, "Can’t open /Volumes/My Drive/Day 1/clip.mov: permission denied", false),
            ("media.import", "cannot open \(day)/clip.mov: permission denied", .io, "Can’t open clip.mov: permission denied", details),
            ("media.import", "cannot open \(day) and night/clip.mov", .io, "Can’t open \(day) and night/clip.mov", false),
            ("media.import", "copied /Volumes/A/one.mov to /Volumes/B/two.mov", .io, "Copied one.mov to two.mov", details),
            ("mac.set", "ssh is a name from ~/.ssh/config or user@host", .invalid, "Ssh is a name from ~/.ssh/config or user@host", false),
            // Nothing in quotes is changed.
            ("media.import", "cannot read \"cannot sleep.mov\"", .io, "Can’t read \"cannot sleep.mov\"", false),
            ("layer.create", "\"/Volumes/A/one.mov\" is not in the layer", .invalid, "\"/Volumes/A/one.mov\" is not in the layer", false),
            // Parts for agents go, wherever they stand.
            ("media.import", "clip_1a2b3c4d5e6f cannot be read; check that the disk is connected", .io, "Check that the disk is connected", details),
            ("clip.add", "clip clip_1a2b3c4d5e6f: 5 s of the file in 0.02 s is a speed of 250", .invalid, "5 s of the file in 0.02 s is a speed of 250", details),
            ("clip.add", "Beach (clip_1a2b3c4d5e6f) is in the way; use mode \"push\" to make room", .conflict, "Beach is in the way", details),
            ("export.still", "Sea.mov exists; pass overwrite true to replace it", .conflict, "Sea.mov exists", details),
            ("export.file", "export.file failed. No space left on device", .io, "No space left on device", details),
            // An id is one only when it can't be a word.
            ("track.remove", "No music on this track", .invalid, "No music on this track", false),
            ("clip.move", "music is locked", .locked, "Music is locked", false),
            ("clip.move", "This track is locked", .locked, "This track is locked", false),
            ("clip.move", "track voice_over is locked", .locked, "This track is locked", details),
            ("clip.move", "track_1a2b3c4d5e6f is locked", .locked, "This track is locked", details),
            ("clip.move", "project_1a2b3c4d5e6f is locked by backup", .locked, "Couldn’t move the clips", details),
            ("project.open", "/Volumes/Trip/Sea.bombilla is open in another editor process", .locked, "Sea.bombilla is open in another Bombilla", details),
            ("layer.create", "The layer could not be drawn\nline 3: undefined", .io, "The layer could not be drawn", details),
            ("audio.record", VoiceRecorder.notAllowed.message, .io, "The microphone is not allowed for this app. Allow it when macOS asks, or in System Settings › Privacy & Security › Microphone", details),
        ]
        var wrong: [String] = []
        for (tool, said, code, words, more) in shown {
            let line = plain(tool, said, code: code, .object(["folder": .string(day)]))
            if line != .init(text: words, hidden: more) { wrong.append("\(said) → \(line.text)\(line.hidden ? " + Details" : "")") }
        }
        check("a reason that a person can act on is said, with the rest behind Details", wrong.isEmpty, wrong.joined(separator: " | "))
        let long = plain("media.import", "The film " + String(repeating: "is long and ", count: 20) + "ends"), steps = plain("media.import", "The disk " + String(repeating: "is slow and ", count: 15) + "stops. Connect it again")
        check("a message too long for the line is cut, never taken away", long.text.hasPrefix("The film is long") && long.text.hasSuffix("…") && long.text.count <= 160 && long.hidden && steps == .init(text: "Connect it again", hidden: true), "\(long.text) | \(steps.text)")
        // And all of it can be read beside the button, in the smallest window.
        if let w = window {
            let frame = w.frame
            go(to: .edit)
            w.setContentSize(NSSize(width: 1000, height: 700))
            var cut: [String] = []
            for line in [long.text, plain("audio.record", VoiceRecorder.notAllowed).text] {
                show(line, details: line)
                await pause(0.2)
                w.contentView?.layoutSubtreeIfNeeded()
                if !toast.isWhole { cut.append("\(line.count) characters in \(toast.frame.size)") }
            }
            check("and the whole line can be read in a window of 1000 by 700", cut.isEmpty, cut.joined(separator: " | "))
            show("")
            w.setFrame(frame, display: true)
        }
        let hidden: [(String, String)] = [
            ("notes.read", "no note named day; call notes_list"), ("transcript.get", "call transcript_list first"), ("transcript.get", "no transcript with id transcript_1a2b3c4d5e6f"),
            ("clip.add", "videoBitrateMbps must be above 0"), ("clip.move", "\(clip) is not on this track"), ("clip.move", "pass ids, or use clip.setSpeed"),
            ("track.remove", "voice_over holds clips"), ("audio.record", "settings.hyperframes.command is empty"), ("audio.record", "hyperframes.command is empty"), ("ui.landing", "mode is makeRoom or overwrite"),
        ]
        let leaks = hidden.map { ($1, self.plain($0, $1)) }.filter { said, line in
            !line.hidden || ["_", "call ", "videoBitrate", clip, "clip.set", "hyperframes", "mode"].contains(where: line.text.contains)
        }
        check("what only an agent can use is behind Details, and no tool, parameter or id is in the line", leaks.isEmpty, leaks.map { "\($0) → \($1.text)" }.joined(separator: " | "))
        for _ in 0..<2 { _ = try await call("history.undo", [:]) }
        // Every tool there is, as this app and MCP write it.
        let names = (runtime.tools + uiTools).flatMap { [$0.name, $0.name.replacingOccurrences(of: ".", with: "_")] }
        let said = names.filter { self.plain("clip.add", "call \($0) first").text.contains($0) }
        check("the name of a tool never reaches the line", said.isEmpty && names.count > 200, "\(names.count) names, shown: \(said.prefix(5))")

        // In the window: the line, and the whole story behind it.
        show("-")
        sayFailure("footage.copy", EditorError(.io, "/Volumes/Trip has 12 GB free and the footage is 49 GB; pass overwrite or call footage_list"))
        let text = message?.0 ?? "", button = toast.button
        check("how much space is missing is said, and the original is behind Details", text == "Trip has 12 GB free and the footage is 49 GB" && button?.0 == "Details", "\(text), \(button?.0 ?? "no button")")
        button?.1()
        check("  and Details has it whole", await shortcutAlert(window, containing: "footage_list"), "")
        if let sheet = window?.attachedSheet { window?.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
        _ = await until { self.window?.attachedSheet == nil }
        show("")
    }
}
