import AppKit
import EditorCore
import EditorKit

/// What the window says when something cannot be done.
extension MainWindowController {
    func testMessages(_ app: AppDelegate, _ check: (String, Bool, String) -> Void) async throws {
        _ = await front(window)
        go(to: .edit)
        window?.makeFirstResponder(timeline)
        func run(_ tool: String) async -> String {
            guard let item = app.entries.first(where: { ($0.representedObject as? AppDelegate.Entry)?.tool == tool }) else { return "no item" }
            show("-")
            app.runEntry(item)
            _ = await until { self.message?.0 != "-" }
            return message?.0 ?? ""
        }
        timeline.select([])
        let none = await run("clip.detachAudio")
        check("a command that needs a clip says to click one", none == "Click a clip in the timeline first", none)

        let end = project?.duration.seconds ?? 0
        _ = try await call("player.seek", ["time": .number(end)])
        show("-")
        await runTool("clip.freezeFrame", .object(["time": .number(end + 30)]))
        let freeze = message?.0 ?? ""
        check("a menu item that fails says why without the tool's name", !freeze.isEmpty && freeze != "-" && !freeze.contains("freezeFrame") && freeze.first?.isUppercase == true, freeze)

        show("-")
        await runTool("clip.setSpeed", .object(["ids": .array([.string("clip_nothere")]), "speed": .number(2)]))
        let text = message?.0 ?? "", button = toast.button
        check("what only an agent can read waits behind Details", text == "Couldn’t change the speed" && button?.0 == "Details", "\(text), \(button?.0 ?? "no button")")
        button?.1()
        let told = await shortcutAlert(window, containing: "clip_nothere")
        if let sheet = window?.attachedSheet { window?.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
        _ = await until { self.window?.attachedSheet == nil }
        check("  and Details shows it", told, "")

        // The same words the tools give agents, sorted as a person would.
        let said = ["There is no clip at the playhead", "No space left on the disk.", "Can’t read holiday_beach.mov"], odd = ["no clip with id clip_1a2b3c", "no project is open; call project.open or project.create first", "videoBitrateMbps must be above 0"]
        let wrong = said.filter { self.plain("clip.add", $0).hidden } + odd.filter { !self.plain("clip.add", $0).hidden }
        check("a message with an id, a tool or a parameter is not shown as it is", wrong.isEmpty, wrong.joined(separator: " | "))

        let failed = await followInStatus("Copying", "footage.copy", ["folder": .string(NSTemporaryDirectory()), "ids": .array([.string("media_nothere")])])
        check("a copy that fails says so, with the reason behind Details", failed == nil && message?.0.hasPrefix("Couldn’t copy the footage") == true && message?.0.contains("media_nothere") == false && toast.button?.0 == "Details", message?.0 ?? "")
        show("")
    }
}
