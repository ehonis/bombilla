import AppKit
import EditorCore
import EditorKit

/// The self-test's part on what a person is told when a sound can't keep step
/// with its shot: whole, in words for them, and before the mouse lets go.
extension MainWindowController {
    func testReasons(asset: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        guard let session = openSession, let size = window?.frame, let before = await currentProject(), let known = try? before.asset(asset) else { return check("a film for the reasons", false, "") }
        defer { window?.setFrame(size, display: true); editPlace.resized() }
        resize(width: 1000, height: 700)
        editPlace.resized()
        // The same movie under a name as cameras and people give them.
        var long = known
        (long.id, long.name) = (.random("media"), "Interview with the whole climbing team, second take.mov")
        try await session.apply([AddMedia(assets: [long])])
        for name in [asset, long.id] { try await testReasons(name, in: session, short: name == asset, check) }
        for _ in 0..<80 where await currentProject() != before { _ = try? await call("history.undo", [:]) }
        _ = await until { self.timeline.project?.tracks == before.tracks }
        timeline.select([])
    }

    /// Three shots of 4 s, the sound of the second from half a second before it, and music on its lane from 10.6 s on.
    private func testReasons(_ asset: EntityID, in session: EditorSession, short: Bool, _ check: (String, Bool, String) -> Void) async throws {
        guard let (main, over, a, b, _, o, _) = try await stage(asset), let called = try? project?.asset(asset).name else { return check("a film for the reasons", false, "") }
        func s(_ x: Double) -> Time { Time(seconds: x) }
        let bot = EditContext(author: Author(kind: .agent, id: "reasons")), which = short ? "" : " (a long name)"
        @discardableResult func agent(_ name: String, _ args: [String: JSONValue]) async throws -> JSONValue { try await EditContext.$current.withValue(bot) { try await self.call(name, args) } }
        func made(_ r: JSONValue) -> EntityID { EntityID(r["applied"]?.arrayValue?.first?["args"]?["id"]?.stringValue ?? "") }
        let lane = made(try await agent("track.add", ["kind": .string("audio")]))
        for (at, from, length) in [(3.5, 4.5, 4.0), (10.6, 1, 33)] { try await agent("clip.add", ["asset": .string(asset.raw), "track": .string(lane.raw), "start": .number(at), "sourceStart": .number(from), "sourceDuration": .number(length)]) }
        let card = made(try await agent("plan.add", ["what": .string("Reason")]))
        try await agent("plan.attach", ["card": .string(card.raw), "media": .string(asset.raw), "from": .number(0), "to": .number(4)])
        guard let start = await currentProject() else { return }
        _ = await until { self.timeline.project?.tracks == start.tracks && self.planStrip.plan.rows.contains { $0.card.id == card && !$0.card.takes.isEmpty } }
        timeline.pixelsPerSecond = 40
        timeline.scrollView?.contentView.scroll(to: .zero)
        func whole() -> Bool { timeline.plan.map(timeline.fits) == true }

        // A slide that would take the sound into the music.
        let why = "keeps step with its shot, and \(Landing.name(start.tracks.last!.clips.last!, in: start)) is in the way"
        timeline.select([])
        if let d = HandDrag(self, clip: b, [.command, .shift]) {
            d.go(by: 140, 0, [.command, .shift, .control])
            let p = timeline.plan
            check("a slide that is refused says why, in red\(which)", p?.label.hasSuffix(short ? why : " is in the way") == true && p?.label.contains("keeps step with its shot, and ") == true && whole() && p?.limited == true && p?.note.isEmpty == true && !d.takes && timeline.shown?.tracks == start.tracks, "\(p?.label ?? "") \(p?.note ?? ""), whole \(whole())")
            d.go(by: -100, 0, [.command, .shift, .control])
            check("  and one that fits slides\(which)", timeline.plan?.label.hasPrefix("Slide +1.00 s") == true && timeline.plan?.limited == false && d.takes, timeline.plan?.label ?? "")
            d.go(by: 100, 0, [.command, .shift, .control])
            d.letGo()
            _ = await until(0.4) { false }
            check("  and let go it changes nothing\(which)", await currentProject()?.tracks == start.tracks, "")
        } else { check("a shot to slide", false, "") }

        // A trim that leaves the sound behind.
        let edge = NSPoint(x: timeline.xPosition(s(4)) - 2, y: timeline.point(at: s(3), track: main)?.y ?? 0), d = HandDrag(self, at: edge)
        d.go(by: 140, 0, .control)
        let note = timeline.plan?.note ?? ""
        check("a trim at 1000 points says all of why a sound stayed\(which)", note.contains("stayed where it was, out of step with its shot") && note.hasSuffix(" is in the way") && !note.contains("footage left") && note.contains("long") && whole(), "\(timeline.plan?.label ?? "") \(note), whole \(whole())")
        if short { check("  with the whole name where there is room", note.contains(called.replacingOccurrences(of: ".\((called as NSString).pathExtension)", with: "") + " is in the way"), note) }
        d.go(by: -120, 0, .control)
        check("  and when nothing stays, how much footage is left\(which)", timeline.plan?.note.contains("footage left") == true, timeline.plan?.note ?? "")
        d.cancel()
        _ = await until { self.timeline.plan == nil }
        guard short else { return }

        // What a person reads has neither the number nor the name of a command in it.
        func refused(_ name: String, _ act: () async -> Void) async {
            timeline.go(to: s(4))
            _ = await until { self.timeline.pendingSeek == nil && self.timeline.playhead == s(4) }
            show("-")
            await act()
            _ = await until(5) { self.message?.0 != "-" }
            let said = message?.0 ?? "", now = await currentProject()
            check("\(name) that is refused says why, and no command's name", said.hasSuffix(why) && !said.localizedCaseInsensitiveContains("command ") && !said.contains("clip."), said)
            check("  and changes nothing", now?.tracks.map { $0.clips } == timeline.project?.tracks.map { $0.clips } && now?.tracks.first?.clips == start.tracks.first?.clips && now?.media == start.media, "")
        }
        await refused("a take") { [planStrip] in
            guard let r = planStrip.plan.rows.first(where: { $0.card.id == card }) else { return }
            let box = planStrip.rect(of: r), i = planStrip.menu(for: mouse(.rightMouseDown, NSPoint(x: box.midX, y: box.midY), in: planStrip))?.item(withTitle: "Add Its Take at Playhead")
            if let i { _ = i.target?.perform(i.action, with: i) }
        }
        // Read only after it was dropped, it turns out to be too long.
        if let file = project?.media.first(where: { $0.id == asset })?.path {
            let fresh = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mov")
            try FileManager.default.createSymbolicLink(at: fresh, withDestinationURL: URL(fileURLWithPath: file))
            defer { try? FileManager.default.removeItem(at: fresh) }
            await refused("a file from Finder") { await drop([fresh], at: s(4), track: main) }
            // With a sound for a track that is not there yet, the movie still goes on Main.
            let tone = fresh.deletingPathExtension().appendingPathExtension("wav")
            try FileManager.default.createSymbolicLink(at: tone, withDestinationURL: URL(fileURLWithPath: file))
            defer { try? FileManager.default.removeItem(at: tone) }
            let d = HandDrag(self, urls: [URL(fileURLWithPath: file), tone])
            d.move(to: s(4), .below, .control)
            check("files over a new track that are refused say why", timeline.plan?.label.hasSuffix(why) == true && timeline.plan?.limited == true && !d.takes, timeline.plan?.label ?? "")
            d.cancel()
            _ = await until { self.timeline.plan == nil }
        }
        timeline.select([a, o])
        _ = handleKey("cmd+c")
        try await agent("track.remove", ["id": .string(over.raw), "force": .bool(true)])
        _ = await until { self.timeline.project?.tracks.contains { $0.id == over } == false }
        await refused("⌘V") { _ = handleKey("cmd+v") }
    }
}
