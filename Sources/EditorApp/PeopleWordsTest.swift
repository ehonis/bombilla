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
        // One long word has no space to cut at.
        let unbroken = plain("media.import", "https://example.com/" + String(repeating: "a", count: 200)), after = plain("media.import", "No " + String(repeating: "b", count: 200))
        check("and one long word is cut inside it", [unbroken, after].allSatisfy { $0.text.count == 160 && $0.text.hasSuffix("…") && $0.hidden }, "\(unbroken.text) | \(after.text)")
        check("a message too long for the line is cut, never taken away", long.text.hasPrefix("The film is long") && long.text.hasSuffix("…") && long.text.count <= 160 && long.hidden && steps == .init(text: "Connect it again", hidden: true), "\(long.text) | \(steps.text)")
        // And all of it can be read beside the button, in the smallest window.
        if let w = window {
            let frame = w.frame
            go(to: .edit)
            w.setContentSize(NSSize(width: 1000, height: 700))
            var cut: [String] = []
            for line in [long.text, unbroken.text, plain("audio.record", VoiceRecorder.notAllowed).text] {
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
        // Every tool there is, as this app and MCP write it.
        let names = (runtime.tools + uiTools).flatMap { [$0.name, $0.name.replacingOccurrences(of: ".", with: "_")] }
        let said = names.filter { self.plain("clip.add", "call \($0) first").text.contains($0) }
        check("the name of a tool never reaches the line", said.isEmpty && names.count > 200, "\(names.count) names, shown: \(said.prefix(5))")

        let strange = Self.realMessages.map { ($0, self.plain("clip.move", $0.said)) }.filter { $1 != .init(text: $0.line ?? "Couldn’t move the clips", hidden: $0.line?.capitalizedFirst != $0.said.capitalizedFirst) }
        check("every message that has a parameter's name in it, which may be a plain word, shows what it should", strange.isEmpty, strange.map { "\($0.said) → \($1.text)\($1.hidden ? " + Details" : "")" }.joined(separator: " | "))

        // Which of several commands it was stands before the reason, and is for agents.
        let several: [(String, EditorError.Code?, String)] = [
            ("command 2 (clip.add): Main is locked", .locked, "Main is locked"), ("command 12 (clip.add): track_1a2b3c4d5e6f is locked", .locked, "This track is locked"),
            ("command 0 (clip.add): track voice_over is locked", .locked, "This track is locked"), ("command 1 (track.set): Sea.mov exists; pass overwrite true to replace it", .conflict, "Sea.mov exists"),
            ("command 1 (clip.move): \(clip) is not on this track", .invalid, "Couldn’t add the clip"),
        ]
        let numbered = several.map { ($0, self.plain("clip.add", $0.0, code: $0.1)) }.filter { $1 != .init(text: $0.2, hidden: true) }
        check("one of several commands that is refused gives the reason alone", numbered.isEmpty, numbered.map { "\($0.0) → \($1.text)" }.joined(separator: " | "))
        for _ in 0..<2 { _ = try await call("history.undo", [:]) }
        await refuseBatch()
        let reason = message?.0 ?? "nothing", more = toast.button
        more?.1()
        check("and so it does in the window, with the command behind Details", await shortcutAlert(window, containing: "(clip.add): ") && reason.hasSuffix(" is locked") && !reason.lowercased().contains("command") && more?.0 == "Details", "\(reason), \(more?.0 ?? "no button")")
        if let sheet = window?.attachedSheet { window?.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
        _ = await until { self.window?.attachedSheet == nil }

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

    /// Two clips at once for a main track that is locked.
    func refuseBatch() async {
        guard let p = project, let main = p.tracks.first(where: { $0.kind == .main }), let file = main.clips.first?.asset else { return show("no film") }
        _ = try? await call("track.set", ["id": .string(main.id.raw), "locked": .bool(true)])
        _ = await until { self.project?.tracks.first { $0.id == main.id }?.locked == true }
        show("-")
        _ = await perform([0, 2].map { AddClip(track: main.id, asset: file, start: Time(seconds: $0), sourceStart: .zero, sourceDuration: Time(seconds: 1)) }, in: openSession)
        _ = try? await call("history.undo", [:])
        _ = await until { self.project?.tracks.first { $0.id == main.id }?.locked == main.locked }
    }

    /// Messages that the app really gives and that hold a parameter's name which is also a plain word,
    /// each with the line it becomes; nil: nothing in it is for a person. A new message that reads
    /// wrong here is written anew, the rule stays (docs/architecture.md).
    private static let realMessages: [(said: String, line: String?)] = [
        // The name and what it takes.
        ("window is one of history, project, agent, settings, keys, shortcuts, notes, accounts", nil),
        ("library is one of show, hide, toggle", nil),
        ("place is one of \(PlaceName.allCases.map(\.rawValue).joined(separator: ", "))", nil),
        ("panel is one of \(tabLabels.joined(separator: ", "))", nil),
        ("aspect is 3:4, 4:5, 1:1 or none", nil),
        ("tool is select or blade", nil),
        ("side is left or right", nil),
        ("mode is makeRoom or overwrite", nil),
        ("mode is solid, gradient, three or none", nil),
        ("source is none, vision or imported", nil),
        ("container is mp4 or mov", nil),
        ("input is normal, dlogm or lut", nil),
        ("output is frames, video, still or audio", nil),
        ("engine is text, shape, html or script", nil),
        ("locked must be true or false", nil),
        ("input \"lut\" needs a .cube file, and only it takes one", nil),
        ("path goes with input \"lut\"", nil),
        ("input \"lut\" needs path, a .cube file", nil),
        ("mode \"section\" needs section", nil),
        ("mcp.token cannot be set here", nil),
        // A reason, and then what an agent passes.
        ("the clip would start before 0 s; use mode \"ripple\" to extend it there", "The clip would start before 0 s"),
        ("the trimmed clip would overlap clip Beach; use mode \"ripple\" to push it, or \"roll\" to move the cut", "The trimmed clip would overlap clip Beach"),
        ("no clip touches that edge; use mode \"place\"", "No clip touches that edge"),
        ("clip Beach does not touch that edge; use mode \"place\"", "Clip Beach does not touch that edge"),
        ("clip_1a2b3c4d5e6f would overlap clip_2a2b3c4d5e6f; pass ripple true or make room", nil),
        ("track track_1a2b3c4d5e6f has 3 clips; pass force to remove them too", nil),
        ("clip would overlap clip Beach (1-2 s) on track track_1a2b3c4d5e6f; use mode \"push\" to make room, \"overwrite\" to cut it away, or choose another start", nil),
        ("a profile named Beach exists; pass replace true to overwrite it", "A profile named Beach exists"),
        ("holiday.mov exists; pass overwrite true to replace it (the old file goes to the Trash)", "holiday.mov exists"),
        ("every face found in Beach is covered already; pass person to cover one again", "Every face found in Beach is covered already"),
        ("nothing would move: the nearest place where they fit together is where they are. Pass ripple true to let the main track close up behind them, or another start",
         "Nothing would move: the nearest place where they fit together is where they are"),
        // Plain English with the same words.
        ("no export preset YouTube to start from", "No export preset YouTube to start from"),
        ("open a project and go to Plan first", "Open a project and go to Plan first"),
        ("No range is marked: press I and O, or give start and end", "No range is marked: press I and O, or give start and end"),
        ("holiday.mov appeared during the export; nothing was replaced", "holiday.mov appeared during the export; nothing was replaced"),
        ("The person is answering a question over the window. Wait until they have", "The person is answering a question over the window. Wait until they have"),
        ("the project changed. Choose where to save it again", "The project changed. Choose where to save it again"),
        ("That gap is not as it was any more, so nothing was closed", "That gap is not as it was any more, so nothing was closed"),
        ("Already recording; stop first", "Already recording; stop first"),
        ("a project holds up to 26 versions; remove one first", "A project holds up to 26 versions; remove one first"),
        ("this version is being edited; go to another one first", "This version is being edited; go to another one first"),
        ("end must be after start", "End must be after start"),
    ]
}
