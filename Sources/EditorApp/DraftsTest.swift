import AppKit
import EditorCore
import EditorKit

/// A comment or an answer that is not finished: it stays, is never added by itself,
/// and never turns up in another film. Notes of another film beside it.
extension MainWindowController {
    private var someAgent: EditContext { EditContext(author: Author(kind: .agent, name: "self-test", id: "self-test")) }

    private func asAgent(_ tool: String, _ args: [String: JSONValue]) async throws {
        _ = try await EditContext.$current.withValue(someAgent) { try await call(tool, args) }
    }

    /// The field that is there now: the panel makes new ones.
    private func draftField(_ hint: String) -> AddField? {
        window?.contentView?.allSubviews.compactMap { $0 as? AddField }.first { $0.placeholderString == hint && !$0.isHiddenOrHasHiddenAncestor }
    }

    private func said(_ hint: String) -> String { draftField(hint).map { $0.currentEditor()?.string ?? $0.stringValue } ?? "no field" }

    private func type(_ text: String, _ hint: String) async {
        _ = await until { self.draftField(hint) != nil }
        guard let field = draftField(hint) else { return }
        await Hands.click(field)
        guard let editor = field.currentEditor() as? NSTextView else { return }
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    private var allComments: [Comment] { (project?.comments ?? []) + (project?.plan.flatMap(\.comments) ?? []) }
    private var allSaid: Int { allComments.count + allComments.flatMap(\.replies).count }

    func testDrafts(_ app: AppDelegate, _ check: (String, Bool, String) -> Void) async throws {
        guard await front(window), project != nil else { return check("a film to comment on", false, "") }
        let cut = "Comment at the playhead", shot = "Comment on this shot", start = allSaid
        go(to: .edit, tab: "Comments")
        var lost: [String] = []
        func holds(_ text: String, _ hint: String, _ after: String) async {
            await pause(0.25)
            if said(hint) != text || allSaid != start { lost.append("\(after): “\(said(hint))”, \(allSaid - start) added") }
        }
        await type("The light is", cut)
        await Hands.click(timeline, at: NSPoint(x: timeline.visibleRect.midX, y: timeline.visibleRect.minY + 8))
        let left = draftField(cut).map { $0.currentEditor() == nil } == true
        await holds("The light is", cut, "a click on the timeline")
        await type("The light is better", cut)
        await Hands.press("cmd+f")
        let searching = (window?.firstResponder as? NSTextView)?.delegate === mediaPanel.browser.search
        await pause(0.2)
        await Hands.press("escape")
        go(to: .edit, tab: "Comments")
        await holds("The light is better", cut, "⌘F and back")
        await type("The light is better in", cut)
        try await asAgent("ui.place", ["place": .string("plan")])
        await pause(0.2)
        try await asAgent("ui.place", ["place": .string("edit"), "tab": .string("Comments")])
        await holds("The light is better in", cut, "an agent's ui.place")
        check("an unfinished comment stays and is not added: a click, ⌘F, an agent that goes elsewhere", lost.isEmpty && left && searching, "\(lost), left \(left), searching \(searching)")

        // An agent's comment makes the panel anew, with the field left and while it is typed in.
        lost = []
        window?.makeFirstResponder(timeline)
        try await asAgent("comment.add", ["text": .string("Is this the take?"), "time": .number(0), "id": .string("comment_drafts")])
        _ = await until { self.draftField("Reply") != nil }
        if said(cut) != "The light is better in" { lost.append("left: “\(said(cut))”") }
        await type("The light is better in the second", cut)
        try await asAgent("comment.reply", ["id": .string("comment_drafts"), "text": .string("The first one is dark.")])
        await pause(0.3)
        if said(cut) != "The light is better in the second" { lost.append("typing: “\(said(cut))”") }
        await type("The second, but", "Reply")
        await Hands.click(timeline, at: NSPoint(x: timeline.visibleRect.midX, y: timeline.visibleRect.minY + 8))
        try await asAgent("comment.add", ["text": .string("And here?"), "time": .number(0.2), "id": .string("comment_drafts2")])
        _ = await until { self.project?.comments.contains { $0.id == "comment_drafts2" } == true }
        await pause(0.3)
        let answer = commentsPanel.controls["comment.reply.comment_drafts"]?.stringValue ?? "", other = commentsPanel.controls["comment.reply.comment_drafts2"]?.stringValue ?? ""
        check("and stays when an agent's edit makes the panel anew, also an answer, in its own comment", lost.isEmpty && answer == "The second, but" && other.isEmpty && said(cut) == "The light is better in the second" && allSaid == start + 3,
              "\(lost), answer “\(answer)”, other “\(other)”, comment “\(said(cut))”, \(allSaid - start) instead of 3")

        // Return adds it once, and it is the person's.
        let had = allComments.map(\.id)
        if let field = draftField(cut) { await Hands.click(field) }
        await Hands.press("return")
        let added = await until { self.allComments.contains { !had.contains($0.id) } }
        await pause(0.3)
        let new = allComments.filter { !had.contains($0.id) }
        check("Return adds it once, as the person's, and empties the field", added && new.count == 1 && new.first?.by == nil && new.first?.text == "The light is better in the second" && said(cut).isEmpty && window?.firstResponder === timeline,
              "\(new.map { "\($0.by ?? "You"): \($0.text)" }), field “\(said(cut))”")
        await type("Never mind", cut)
        await Hands.press("escape")
        let dropped = said(cut).isEmpty && window?.firstResponder === timeline
        commentsPanel.refresh()
        check("Escape drops it", dropped && said(cut).isEmpty && allSaid == start + 4, "“\(said(cut))”, \(allSaid - start)")
        // The comment goes, and what was to be its answer with it.
        _ = try await call("comment.remove", ["ids": .array([.string("comment_drafts")])])
        _ = await until { self.commentsPanel.controls["comment.reply.comment_drafts"] == nil }
        _ = try await call("history.undo", [:])
        _ = await until { self.commentsPanel.controls["comment.reply.comment_drafts"] != nil }
        check("an answer goes with its comment", commentsPanel.controls["comment.reply.comment_drafts"]?.stringValue == "", commentsPanel.controls["comment.reply.comment_drafts"]?.stringValue ?? "no field")
        _ = try await call("comment.remove", ["ids": .array((["comment_drafts", "comment_drafts2"] + new.map(\.id.raw)).map { .string($0) })])

        // A card and back.
        for id in ["card_drafts1", "card_drafts2"] { _ = try await call("plan.add", ["what": .string("A shot"), "id": .string(id)]) }
        go(to: .plan, tab: "Board")
        _ = await until { self.planPanel.plan.rows.contains { $0.card.id == "card_drafts2" } }
        planPanel.show(card: "card_drafts1")
        await type("Closer", shot)
        planPanel.show(card: "card_drafts2")
        await pause(0.2)
        let second = said(shot)
        await type("Wider", shot)
        planPanel.show(card: "card_drafts1")
        await pause(0.2)
        let first = said(shot)
        planPanel.show(card: "card_drafts2")
        await pause(0.2)
        check("a card keeps its own unfinished comment", second.isEmpty && first == "Closer" && said(shot) == "Wider" && allSaid == start, "“\(second)”, “\(first)”, “\(said(shot))”, \(allSaid - start) added")
        // An agent goes elsewhere while the person types what a card shows: that edit is the person's.
        planPanel.show(card: "card_drafts1")
        if let field = planPanel.controls["card.shot"] as? NSTextField {
            window?.makeFirstResponder(field)
            (field.currentEditor() as? NSTextView)?.insertText("The harbor", replacementRange: NSRange(location: 0, length: field.stringValue.utf16.count))
        }
        try await asAgent("ui.place", ["place": .string("edit")])
        await InspectorEdits.settled()
        _ = await until { self.project?.plan.first { $0.id == "card_drafts1" }?.shot == "The harbor" }
        let what = project?.plan.first { $0.id == "card_drafts1" }?.shot ?? "", by = try await call("history.list", [:])["changes"]?.arrayValue?.last?["by"]?.stringValue ?? "nobody"
        check("what was typed on a card when an agent went elsewhere is the person's edit", what == "The harbor" && by == "person", "“\(what)” by \(by)")

        try await testDraftsOfVersions(cut, shot, check)
        _ = try await call("plan.remove", ["ids": .array([.string("card_drafts1"), .string("card_drafts2")])])
        go(to: .edit)
        window?.makeFirstResponder(timeline)
    }

    /// Every version has comments of its own, so what is typed about the cut is about that version. The plan is shared.
    private func testDraftsOfVersions(_ cut: String, _ shot: String, _ check: (String, Bool, String) -> Void) async throws {
        // With versions already, the one that is open is the first here.
        let had = project?.version, b = EntityID("version_drafts"), a = had ?? "version_drafts_before", start = allSaid, reply = "comment.reply.comment_drafts3"
        _ = try await call("comment.add", ["text": .string("Is this the take?"), "time": .number(0), "id": .string("comment_drafts3")])
        go(to: .edit, tab: "Comments")
        _ = await until { self.commentsPanel.controls[reply] != nil }
        await type("The second", "Reply")
        await type("Darker", cut)
        /// What waits in the version that is open now.
        func waiting(_ v: EntityID?) async -> String {
            let there = await until { self.project?.version == v }
            await pause(0.25)
            return (there ? "" : "not there: ") + said(cut) + "/" + (commentsPanel.controls[reply]?.stringValue ?? "no field")
        }
        // The version is made while the comment is typed in.
        _ = try await call("version.add", ["id": .string(b.raw)])
        let new = await waiting(b), keys = window?.firstResponder === timeline
        await type("Brighter", cut)
        _ = try await call("version.switch", ["id": .string(a.raw)])
        let first = await waiting(a)
        _ = try await call("version.switch", ["id": .string(b.raw)])
        let second = await waiting(b)
        go(to: .plan, tab: "Board")
        planPanel.show(card: "card_drafts2")
        await pause(0.2)
        let card = said(shot)
        go(to: .edit, tab: "Comments")
        check("an unfinished comment on the cut, or an answer, is in its own version only, and one on a card is in all", new == "/" && keys && first == "Darker/The second" && second == "Brighter/" && card == "Wider" && allSaid == start + 1,
              "new “\(new)”, keys with the timeline \(keys), A “\(first)”, B “\(second)”, card “\(card)”, \(allSaid - start) instead of 1")
        // One version left is a film without versions.
        _ = try await call("version.switch", ["id": .string(a.raw)])
        _ = try await call("version.remove", ["id": .string(b.raw)])
        let left = await waiting(had)
        check("and stays when the other version is gone, also when it is the only one left", left == "Darker/The second", "“\(left)”")
        if let field = draftField(cut) { await Hands.click(field) }
        await Hands.press("escape")
        _ = try await call("comment.remove", ["ids": .array([.string("comment_drafts3")])])
    }

    /// Opens another film beside the one at `url` and comes back.
    func testOtherFilm(_ url: URL, _ check: (String, Bool, String) -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-other-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let notes = planPlace.notes, cut = "Comment at the playhead", start = allSaid, second = folder.appendingPathComponent("Other")
        guard await front(window) else { return check("a film to leave", false, "") }
        func back() async throws {
            _ = try await call("project.open", ["path": .string(url.path)])
            _ = await until(5) { self.window?.representedURL?.standardizedFileURL.path == url.standardizedFileURL.path }
        }
        // The other film has notes of the same names when it opens, so the same row stays chosen.
        _ = try await call("project.create", ["path": .string(second.path), "name": .string("Other"), "preset": .string("reel")])
        let made = await until(5) { self.project?.name == "Other" }, other = window?.representedURL ?? second
        for n in ["alpha", "beta"] { _ = try await call("notes.write", ["name": .string("zz-\(n)"), "content": .string("The \(n) of the second film")]) }
        try await back()
        for n in ["alpha", "beta"] { _ = try await call("notes.write", ["name": .string("zz-\(n)"), "content": .string("The \(n) of the first film")]) }
        go(to: .edit, tab: "Comments")
        await type("Only for this film", cut)
        go(to: .plan, tab: "Agent notes")
        await notes.reloadNow()
        if let table = notes.list as? NSTableView { table.selectRowIndexes([0], byExtendingSelection: false) }
        _ = await until { notes.text.string.contains("first film") }
        // A note is asked for, and its answer is on the way when the other film opens.
        let (gate, open) = AsyncStream<Void>.makeStream()
        notes.held = Task { for await _ in gate {} }
        let late = Task { await notes.open("zz-alpha") }
        await pause(0.2)
        notes.held = nil
        _ = try await call("project.open", ["path": .string(other.path)])
        let opened = await until(5) { self.project?.name == "Other" } && made
        await notes.reloadNow()
        let own = await until { notes.text.string.contains("second film") }
        open.finish()
        await late.value
        await pause(0.2)
        check("another film shows its own note, in the same row, and a late answer for the film before shows nothing", opened && own && notes.text.string.contains("alpha of the second film"), "opened \(opened), in time \(own), “\(notes.text.string.prefix(60))”")
        go(to: .edit, tab: "Comments")
        _ = await until { self.draftField(cut) != nil }
        let there = said(cut)
        try await back()
        go(to: .edit, tab: "Comments")
        _ = await until { self.draftField(cut) != nil }
        check("an unfinished comment is not in another film, and waits in its own", there.isEmpty && said(cut) == "Only for this film" && allSaid == start, "there “\(there)”, here “\(said(cut))”, \(allSaid - start) added")
        if let field = draftField(cut) { await Hands.click(field) }
        await Hands.press("escape")
        // The film is closed after the list is asked for and before it is read.
        go(to: .plan, tab: "Agent notes")
        await notes.reloadNow()
        show("-")
        var closed = false
        notes.beforeRead = { [runtime] in
            notes.beforeRead = nil
            closed = (try? await runtime.editor.closeProject()) != nil
        }
        await notes.reloadNow()
        notes.beforeRead = nil
        check("notes that are read while films change say nothing", closed && message?.0 == "-", "closed \(closed), \(message?.0 ?? "")")
        try await back()
        for n in ["alpha", "beta"] { _ = try? await call("notes.remove", ["name": .string("zz-\(n)")]) }
    }
}
