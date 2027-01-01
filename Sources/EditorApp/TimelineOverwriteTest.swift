import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    func testEarlyOverwrite(_ video: URL, _ main: EntityID, _ start: Project, _ check: (String, Bool, String) -> Void) async throws {
        // A fresh path makes Finder read the length even though the test movie is in the library.
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(video.pathExtension)
        try FileManager.default.createSymbolicLink(at: path, withDestinationURL: video)
        defer { try? FileManager.default.removeItem(at: path) }
        for accept in [false, true] {
            let d = HandDrag(self, urls: [path])
            d.move(to: Time(seconds: 2), .track(main), [.command, .control])
            let guess = timeline.plan?.losses
            check("an unread Finder file says its length is being read", timeline.plan?.note.contains("Reading length…") == true, timeline.plan?.note ?? "")
            d.letGo()
            let waiting = await until { self.timeline.pendingOverwrite?.ready == true }
            let preview = timeline.plan
            let same = await currentProject()?.tracks == start.tracks
            check("a longer overwrite waits with the corrected cuts visible", waiting && same && preview?.losses != guess && preview?.losses.count == 3, preview?.cost ?? "")
            guard waiting else { return }
            dragSettingsChanged(updating: false)
            check("the bar keeps showing Overwrite after the keys come up", timelineBar.landing.mode == .overwrite, "")
            if accept {
                press(36, "\r", [])
                let placed = await until { self.timeline.plan == nil && self.timeline.project?.tracks == preview?.project.tracks }
                check("Return applies exactly the corrected preview", placed, "")
                if placed { _ = try await call("history.undo", [:]) }
            } else {
                press(53, "\u{1b}", [])
            }
            let back = await until { self.timeline.plan == nil && self.timeline.project?.tracks == start.tracks && self.timeline.project?.media == start.media }
            check(accept ? "one undo restores both the cut and the library" : "Escape cancels the whole overwrite", back, "")
        }
    }
}
