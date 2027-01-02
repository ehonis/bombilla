import AppKit
import EditorCore
import EditorKit
import MediaEngine
import Posting

/// The self-test's part on what counts as a look at a post, in the real window
/// with pretended accounts. The rules themselves are `Sight`'s, with unit
/// tests of their own; here is what the window tells it.
extension MainWindowController {
    func testPosts(_ check: (String, Bool, String) -> Void) async throws {
        #if DEBUG
        guard ProcessInfo.processInfo.environment["BOMBILLA_FAKE_PLATFORMS"] == "connected", let app = NSApp.delegate as? AppDelegate, let posting = app.posting, let window,
              let film = project?.media.first(where: { $0.info.video != nil && !$0.isImage })?.path else { return }
        let agent = EditContext(author: Author(kind: .agent, name: "self-test", id: "self-test")), before = window.frame
        /// A tool of the app or of the editor, as an agent calls it.
        func ask(_ name: String, _ args: [String: JSONValue]) async throws -> JSONValue {
            guard let tool = runtime.tool(name) ?? uiTools.first(where: { $0.name == name }) else { throw EditorError(.notFound, "no tool \(name)") }
            return try await EditContext.$current.withValue(agent) { try await tool.call(runtime.editor, arguments: .object(args)) }
        }
        for a in app.accounts.list { try await app.accounts.accounts.setAgentRule(a.id, AgentRule(posts: .afterLook, upTo: .public, perDay: 50)) }
        app.accounts.reload()
        // In front if it can be, as it is for a person: the menu bar is then among its windows.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        for _ in 0..<20 where !NSApp.isActive { try? await Task.sleep(nanoseconds: 100_000_000) }
        // It may be behind others here all the same, and has no hand at its mouse.
        sharePlace.pretend = { ($0.isActive, $0.isKey) = (true, true) }
        posting.onlooker.pretendedInput = .distantPast
        var drafts: [String] = []
        func draft(_ title: String, lines: Int = 1) async throws -> String {
            let words = (1...lines).map { "Line \($0) of what stands under it" }.joined(separator: "\n")
            let id = try await ask("post.prepare", ["title": .string(title), "caption": .string(words), "platforms": .array([.object(["platform": .string("youtube"), "file": .string(film)])])])["id"]?.stringValue ?? ""
            drafts.append(id)
            return id
        }
        func seen(_ id: String) -> Bool { (try? posting.poster.book.post(id)).map(posting.onlooker.has) ?? false }
        /// Somebody touches the Mac, and time enough goes by.
        func look(touch: Bool = true) async {
            if touch { try? await Task.sleep(nanoseconds: 300_000_000); posting.onlooker.pretendedInput = Date() }
            try? await Task.sleep(nanoseconds: 3_200_000_000)
        }
        func refused(_ id: String) async -> Bool { (try? await ask("post.send", ["ids": .array([.string(id)]), "asked": .string("post it")])) == nil }

        go(to: .edit)
        resize(width: 1200, height: 860)
        let older = try await draft("The older one")
        try? await Task.sleep(nanoseconds: 1_100_000_000)
        let newer = try await draft("The newer one")

        // Sample before the watch task or the film load can run.
        let fresh = PostModel(posting.poster, accounts: app.accounts, exports: ExportBook(directory: runtime.editor.settings.directory))
        fresh.open(newer)
        let opened = fresh.changed, box = CGSize(width: 600, height: 500)
        var accounts = app.accounts.list
        if !accounts.isEmpty { accounts[0].state = .expired }
        let visible = fresh.laidOut(page: newer, words: box, viewport: box, height: 300, accounts: accounts)
        check("an account change before the first look needs new input", visible && fresh.changed > opened, "visible \(visible), restarted \(fresh.changed > opened)")
        let empty: [(CGSize, CGFloat)] = [(CGSize(width: 0, height: 500), 300), (CGSize(width: 600, height: 0), 300), (box, 0)]
        let counted = empty.filter { viewport, height in
            fresh.left()
            return fresh.laidOut(page: newer, words: box, viewport: viewport, height: height, accounts: app.accounts.list)
        }
        check("a page without a viewport or content height cannot count as in front", counted.isEmpty, "\(counted)")

        // Shown when it is asked for, wherever Share was left.
        var wrong: [String] = []
        for tab in SharePlace.labels {
            go(to: .share, tab: tab)
            go(to: .edit)
            let said = try await ask("ui.post", ["id": .string(older)])
            if posting.inView != older || said["post"]?.stringValue != older || said["tab"]?.stringValue != "Post" || sharePlace.tab != "Post" { wrong.append("\(tab): \(said), \(posting.inView ?? "none")") }
        }
        check("ui.post shows the post it was asked for, wherever Share was left, and says so", wrong.isEmpty, wrong.joined(separator: "; "))

        // The question shows a frozen post, even when the open draft is different.
        let file = try await VideoFile.read(film)
        let parts = [Platform.youtube, .instagram, .tiktok].map { Part(platform: $0, file: film) }
        let caption = (1...20).map { "Line \($0) of a long caption" }.joined(separator: "\n")
        let post = Post(title: "Three destinations", caption: caption, parts: parts)
        let rows = parts.map { LastSight.Row(post: post, part: $0, account: "Studio on \($0.platform.name)", file: file, picture: nil) }
        let question = LastSight(posts: [post], rows: rows)
        posting.confirming = question
        var checked = 0
        for end in [false, true] {
            let edge = PostModel.Edge(page: question.id, end: end)
            if end, let document = posting.words(on: question.id)?.enclosingScrollView?.documentView {
                document.scroll(NSPoint(x: 0, y: document.bounds.height))
            }
            guard await until(3, { posting.inSight.contains(edge) }),
                  let sheet = window.attachedSheet, let content = sheet.contentView,
                  let scroll = posting.words(on: question.id)?.enclosingScrollView, scroll.window === sheet else { break }
            let viewport = scroll.convert(scroll.bounds, to: nil)
            let bounds = content.convert(content.bounds, to: nil)
            let labels = content.allSubviews.compactMap { view -> String? in
                guard let label = view as? NSTextField, label.enclosingScrollView == nil, !label.isHiddenOrHasHiddenAncestor else { return nil }
                let frame = label.convert(label.bounds, to: nil)
                guard !frame.isEmpty, bounds.contains(frame), frame.minY >= viewport.maxY else { return nil }
                return label.stringValue
            }
            guard !posting.inSight.contains(.init(page: question.id, end: !end)),
                  rows.allSatisfy({ labels.contains($0.file.kind($0.part.platform)) && labels.contains($0.account) && labels.contains($0.part.audience) }) else { break }
            checked += 1
        }
        check("the final question keeps every account and audience above the captions at both ends", checked == 2, "ends checked: \(checked)")
        posting.confirming = nil
        _ = await until { window.attachedSheet == nil }

        // The public post comes last. Measure its own audience, not the count above the queue.
        var missingAudiences: [String] = []
        for long in [false, true] {
            let account = long ? "Lantern Street Films and Photography Collective (@lanternstreet.work)" : "Lantern Street (@lantern.street)"
            let rows = [Platform.youtube, .youtube, .instagram].enumerated().map { i, platform in
                var video = file
                video.path = long && i == 0 ? String(repeating: "Ridge at sunset from the valley ", count: 6) + "final.mp4" : "Ridge.mp4"
                let part = Part(platform: platform, file: video.path)
                let post = Post(title: "Post \(i + 1)", caption: "First line\nSecond line\nThird line", parts: [part])
                return LastSight.Row(post: post, part: part, account: account, file: video, picture: nil)
            }
            let queue = LastSight(posts: rows.map(\.post), rows: rows)
            let expected = rows.map(\.part.audience).sorted()
            posting.confirming = queue
            let visible = await until {
                guard let scroll = posting.words(on: queue.id)?.enclosingScrollView, scroll.window === window.attachedSheet,
                      posting.inSight.contains(.init(page: queue.id, end: false)) else { return false }
                let clip = scroll.contentView
                let labels = scroll.allSubviews.compactMap { view -> String? in
                    guard let label = view as? NSTextField, expected.contains(label.stringValue), !label.isHiddenOrHasHiddenAncestor else { return nil }
                    let frame = label.convert(label.bounds, to: clip)
                    return !frame.isEmpty && clip.bounds.contains(frame) ? label.stringValue : nil
                }
                return labels.sorted() == expected
            }
            if !visible { missingAudiences.append(long ? "long names" : "short names") }
            posting.confirming = nil
            _ = await until { window.attachedSheet == nil }
        }
        check("the queue shows all three audiences before scrolling with short and long names", missingAudiences.isEmpty, missingAudiences.joined(separator: ", "))

        // The warning after an export, over a draft that is all in sight.
        warnAfterExport(["a face is cut off at 0:03"], film)
        await look()
        let hidden = !seen(older), no = await refused(older), why = sharePlace.sight().hindrance
        if let sheet = window.attachedSheet { window.endSheet(sheet) }
        check("answering an export's warning is not a look at the draft under it", hidden && no && why == .question, "\(hidden) \(no) \(String(describing: why))")

        // A transient popover can disappear as the warning finishes closing.
        let gone = await until { window.attachedSheet == nil && self.sharePlace.sight().hindrance != .question }
        check("the export warning has closed before opening History", gone, "")
        _ = try await ask("ui.window", ["window": .string("history")])
        func covered() -> Bool {
            let sight = sharePlace.sight()
            return historyPopup.isShown && sight.hindrance == .covered && NSApp.windows.contains {
                $0.title == "History" && $0.isVisible && $0.frame.intersects(sight.words)
            }
        }
        var continuous = await until { covered() }
        for sample in 0..<35 {
            try await Task.sleep(for: .milliseconds(100))
            if sample == 2 { posting.onlooker.pretendedInput = Date() }
            if !covered() { continuous = false }
        }
        let under = !seen(older), over = sharePlace.sight().hindrance
        historyPopup.close()
        check("History covers the draft throughout the look", continuous, continuous ? "" : "Lost cover, last sample \(String(describing: over))")
        check("a draft under the history is not looked at", under && over == .covered && continuous, !under ? "The draft was read" : continuous ? "" : "History lost cover")

        // Nothing over it but a message, which has room of its own.
        _ = await until { window.attachedSheet == nil && !self.historyPopup.isShown }
        show("Your agent exported the film, and has a good deal more to say about how that went than fits on one line of this window")
        await look()
        check("a message covers no word of a post, and a draft in full view counts", seen(older) && !toast.text.isEmpty, "\(sharePlace.sight())")

        try await testPostWords(posting, newer, check)

        // A window made larger by a tool: what fits now was not read because of it.
        resize(width: 1000, height: 660)
        let long = try await draft("A longer one", lines: 9)
        _ = try await ask("ui.post", ["id": .string(long)])
        await look()
        let cut = !seen(long)
        let said = try await ask("ui.place", ["height": .number(9000)])
        await look(touch: false)
        let grown = !seen(long), room = window.screen?.visibleFrame.height ?? 0
        check("no tool makes the window larger than its screen, and it says how large it is", window.frame.height <= room && said["window"]?["height"]?.doubleValue == Double(window.frame.height), "\(window.frame.height) of \(room)")
        await look()
        check("a draft that fits only since a tool made the window larger needs a new look", cut && grown && seen(long), "\(cut) \(grown) \(seen(long)), \(posting.forAgents ?? "")")

        // The same verified file can go into a draft, never into a different one.
        func shown(_ path: String) -> ShownFile { ShownFile(path: path, mark: (try? Editor.mark(URL(fileURLWithPath: path))) ?? "") }
        let export = sharePlace.form
        await export.loadRecent()
        let answer = if let recent = export.recent.first { try? await export.verify(recent.file) } else { nil as String? }
        check("recent exports can be verified in Share", answer?.contains("frames") == true, answer ?? "no file")
        posting.waitForExport()
        let other = await posting.exported(shown(film), for: PostModel.Wait(draft: older))
        check("an export for another draft leaves this one alone", !other && posting.waits(long), "")
        posting.ended(posting.wait, "No space left")
        check("a failed export tells the waiting draft what to do", posting.wait == nil && posting.draftProblem?.remedy.contains("space") == true, posting.draftProblem?.remedy ?? "")
        posting.waitForExport()
        let added = await posting.exported(shown(film), for: posting.wait)
        check("the waiting draft gets the finished film without sending", added && posting.wait == nil && posting.draft?.isDraft == true, "")
        let privateVideo = Part(platform: .youtube, file: film)
        check("a private video names its audience", privateVideo.shortAudience == "Only you", privateVideo.shortAudience)

        let path = "/Workspace/New Folder/Spacewalk.mov"
        let cacheFull = ShareProblem.export(ExportEngine.cacheFull.message)
        let remoteFull = ShareProblem.export("Remote: " + ExportEngine.cacheFull.message)
        check("a full export cache needs space on the Mac doing the work",
              cacheFull.remedy == "Not enough space to prepare the film. Free up space on this Mac."
                  && remoteFull.remedy == "Not enough space to prepare the film. Free up space on the other Mac.",
              "\(cacheFull) \(remoteFull)")
        let missing = ShareProblem.export("the originals of \(path) are not on this Mac")
        let color = ShareProblem.export("Color space Rec.2020 is unsupported")
        let remote = ShareProblem.export("cannot reach the other Mac: not connected")
        check("export diagnoses ignore file names and color spaces", missing.remedy.contains("originals") && color.remedy == "Export failed." && remote.remedy.contains("other Mac"), "\(missing) \(color) \(remote)")
        let error = EditorError(.notFound, "no file at \(path)")
        check("queue errors keep the file’s explanation", ShareProblem.text(for: error) == error.message, ShareProblem.text(for: error))
        var failed = privateVideo
        failed.passes = true
        failed.message = "YouTube ended the sign-in. Connect again"
        let expired = failed.failure
        failed.message = "You’ve used today’s allowance. It starts again at midnight Pacific time"
        check("retryable uploads keep their different remedies", expired.remedy.contains("Reconnect") && failed.failure.remedy.contains("midnight"), "\(expired) \(failed.failure)")

        // Each send needs a distinct film. The fake platforms see copies of the
        // sample with a different length of padding in a QuickTime free box.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (index, event) in ["a background export", "a replacement film", "the picture appearing", "a notice going away"].enumerated() {
            let url = folder.appendingPathComponent("Film-\(index).mov")
            try FileManager.default.copyItem(atPath: film, toPath: url.path)
            func pad() throws {
                let file = try FileHandle(forWritingTo: url)
                defer { try? file.close() }
                try file.seekToEnd()
                try file.write(contentsOf: Data([0, 0, 0, UInt8(8 + index)] + Array("free".utf8) + Array(repeating: 0, count: index)))
            }
            try pad()
            posting.onlooker.pretendedInput = .distantPast
            resize(width: index == 0 ? 1000 : 1440, height: 900)
            if index == 0 { posting.open(older); posting.waitForExport() }
            posting.delayPicture = index == 2
            let id = try await ask("post.prepare", ["title": .string(event), "platforms": .array([.object(["platform": .string("youtube"), "file": .string(url.path)])])])["id"]?.stringValue ?? ""
            drafts.append(id)
            _ = try await ask("ui.post", ["id": .string(id)])
            _ = await until { posting.files.first?.path == url.path && posting.words(on: id) != nil }
            let end = PostModel.Edge(page: id, end: true)
            if index == 0 {
                await posting.add([folder.appendingPathComponent("missing.mov").path])
                try await Task.sleep(for: .milliseconds(400))
                // Leave the last line behind the failure row, regardless of font metrics.
                if let words = posting.words(on: id), let scroll = words.enclosingScrollView {
                    resize(width: nil, height: window.frame.height + words.bounds.height - scroll.contentSize.height)
                }
            }
            if index == 1 { posting.waitForExport(); try pad() }
            if index == 3 { posting.testNotice("An agent changed this draft. Look at it again.") }
            try await Task.sleep(for: .seconds(1))
            let problem = posting.problem
            posting.onlooker.pretendedInput = Date()
            try await Task.sleep(for: .milliseconds(150))
            switch index {
            case 0:
                let cut = !posting.inSight.contains(end)
                let delivered = await posting.exported(shown(film), for: posting.wait)
                check("the other draft keeps its failure and its last line stays out of sight", cut && delivered && problem != nil && posting.problem == problem, "\(cut) \(delivered) \(String(describing: posting.problem))")
            case 1:
                let delivered = await posting.exported(shown(url.path), for: posting.wait)
                posting.flush()
                check("the replacement film landed in the open draft", delivered, "")
            case 2: posting.delayPicture = false
            default: posting.testNotice(nil)
            }
            await look(touch: false)
            let unread = !seen(id), denied = await refused(id)
            check("\(event) cannot count as a look", unread && denied, "unread \(unread), refused \(denied)")
            if index == 0 { resize(width: nil, height: 900); try await Task.sleep(for: .milliseconds(600)) }
            await look()
            let read = seen(id), accepted = await !refused(id)
            check("new input and a full look after \(event) allow the fake send", read && accepted, "read \(read), sent \(accepted), \(posting.inSight)")
        }

        sharePlace.pretend = nil
        posting.onlooker.pretendedInput = nil
        for id in drafts { _ = try? await ask("post.discard", ["id": .string(id)]) }
        for a in app.accounts.list { try await app.accounts.accounts.setAgentRule(a.id, AgentRule()) }
        window.setFrame(before, display: true)
        go(to: .edit)
        #endif
    }
}
