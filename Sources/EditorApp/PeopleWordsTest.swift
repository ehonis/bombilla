import AppKit
import EditorCore
import EditorKit

/// The words of a failure: what a person can act on stays, what was written for
/// an agent waits behind Details.
extension MainWindowController {
    func testWordsForPeople(_ app: AppDelegate, _ check: (String, Bool, String) -> Void) async throws {
        _ = await front(window)
        let clip = project?.tracks.flatMap(\.clips).first?.id.raw ?? "clip_1a2b3c4d5e6f"
        let shown: [(String, String, EditorError.Code?, String)] = [
            ("media.import", "Can't read clip.mov", .io, "Can't read clip.mov"),
            ("media.import", "cannot read /Users/someone/Footage/plan.pdf", .io, "Can’t read plan.pdf"),
            ("clip.move", "This track is locked", .locked, "This track is locked"),
            ("footage.copy", "/Volumes/Trip/Day 1 has 12 GB free and the footage is 49 GB", .io, "Day 1 has 12 GB free and the footage is 49 GB"),
            ("media.import", "iMovie.mov has no picture and no sound", .io, "iMovie.mov has no picture and no sound"),
        ]
        var wrong: [String] = []
        for (tool, said, code, words) in shown {
            let line = plain(tool, said, code: code, .object(["folder": .string("/Volumes/Trip/Day 1")]))
            if line != .init(text: words, hidden: false) { wrong.append("\(said) → \(line.text)\(line.hidden ? " + Details" : "")") }
        }
        check("a reason that a person can act on is said as it is", wrong.isEmpty, wrong.joined(separator: " | "))
        let hidden: [(String, String)] = [
            ("notes.read", "no note named day; call notes_list"), ("transcript.get", "call transcript_list first"), ("transcript.get", "no transcript with id transcript_1a2b3c4d5e6f"),
            ("clip.add", "videoBitrateMbps must be above 0"), ("clip.move", "\(clip) is not on this track"), ("clip.move", "pass ids, or use clip.setSpeed"),
        ]
        let leaks = hidden.map { ($1, self.plain($0, $1)) }.filter { said, line in
            !line.hidden || ["_", "call ", "videoBitrate", clip, "clip.set"].contains(where: line.text.contains)
        }
        check("what only an agent can use is behind Details, and no tool, parameter or id is in the line", leaks.isEmpty, leaks.map { "\($0) → \($1.text)" }.joined(separator: " | "))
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
