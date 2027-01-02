import EditorCore
import EditorKit
import Foundation
import MediaEngine
import Testing
@testable import Posting

/// An agent posts only where the person lets it, only what they have seen, and
/// only when it says that they asked.
@Suite struct AgentSendTests {
    /// The app's tool, called by an agent.
    private func post(_ d: Desk, _ poster: Poster, _ ids: [String], asked: String? = "post it", withoutLook: Bool? = nil) async throws -> JSONValue {
        let editor = try await MainActor.run { EditorRuntime(settings: try UserSettingsStore(directory: d.folder)).editor }
        var args: [String: JSONValue] = ["ids": .array(ids.map { .string($0) })]
        if let asked { args["asked"] = .string(asked) }
        if let withoutLook { args["withoutLook"] = .bool(withoutLook) }
        return try await EditContext.$current.withValue(EditContext(author: Author(kind: .agent, name: "claude", id: "a"))) {
            try await PostTools.send(poster).call(editor, arguments: .object(args))
        }
    }

    /// The reason it did not go, which has to say `words`; nothing may be out or on its way.
    private func refused(_ d: Desk, _ poster: Poster, _ ids: [String], asked: String? = "post it", withoutLook: Bool? = nil, _ words: String, at: SourceLocation = #_sourceLocation) async throws {
        let out = await d.fake.out.count
        do {
            _ = try await post(d, poster, ids, asked: asked, withoutLook: withoutLook)
            Issue.record("it went", sourceLocation: at)
        } catch { #expect("\(error)".contains(words), sourceLocation: at) }
        #expect(await !poster.isSending, sourceLocation: at)
        #expect(await d.fake.out.count == out, sourceLocation: at)
    }

    private func staged(_ d: Desk, _ platform: Platform = .youtube, name: String = "film", bytes: Int = 0, _ change: (inout Post) -> Void = { _ in }) async throws -> Post {
        var p = try await d.draft([platform], file: try await d.film(name, bytes: bytes))
        p.parts[0].bytes = nil
        change(&p)
        try d.posts.save(draft: p)
        return p
    }

    @Test func nothingGoesUntilThePersonLetsIt() async throws {
        let d = try Desk(), a = try await d.connect(.youtube), poster = d.poster, p = try await staged(d)
        try d.accounts.note(seen: p)
        try await refused(d, poster, [p.id], "does not let agents post")
        try await refused(d, poster, [p.id], withoutLook: true, "does not let agents post")
        // Written into the file everyone can write, it changes nothing.
        try d.book.update(a.id) { $0.agents = AgentRule(posts: .whenAsked, upTo: .public, perDay: 20) }
        try await refused(d, poster, [p.id], withoutLook: true, "does not let agents post")
        try await d.accounts.setAgentRule(a.id, AgentRule(posts: .afterLook))
        #expect(try d.book.account(a.id)?.agents?.posts == .afterLook)
        try await refused(d, poster, [p.id], asked: " ", "what the person said")
        try await refused(d, poster, [p.id], asked: nil, "needs asked")
        _ = try await post(d, poster, [p.id], asked: "looks good, post it")
        let done = try await d.settled(poster, p.id)
        #expect(done.parts[0].state == .posted && done.sentBy == "claude" && done.asked == "looks good, post it")
        #expect(await d.fake.out.map(\.privacy) == ["private"])
        try await refused(d, poster, [p.id], "sent already")
    }

    @Test func onlyTheVersionThePersonSaw() async throws {
        let d = try Desk(), a = try await d.connect(.youtube), poster = d.poster
        try await d.accounts.setAgentRule(a.id, AgentRule(posts: .afterLook, upTo: .public))
        let p = try await staged(d)
        try await refused(d, poster, [p.id], "has not looked at this version")
        // Saying that no look is needed does not make it so.
        try await refused(d, poster, [p.id], withoutLook: true, "has not looked at this version")
        for change in [{ $0.title = "Another" }, { $0.caption = "Another" }, { $0.parts[0].privacy = .public }, { $0.parts[0].publishAt = Date().addingTimeInterval(86_400) },
                       { $0.parts[0].title = "Another" }, { $0.parts[0].caption = "Another" }, { $0.parts[0].fingerprint = "1 2" }, { $0.parts.append($0.parts[0]) }] as [(inout Post) -> Void] {
            try d.accounts.note(seen: p)
            var other = p
            change(&other)
            try d.posts.save(draft: other)
            try await refused(d, poster, [p.id], "has not looked at this version")
        }
        try d.posts.save(draft: p)
        _ = try await post(d, poster, [p.id])
        #expect(try await d.settled(poster, p.id).parts[0].state == .posted)
    }

    @Test func stagingAndPostingInOneGoTakesBothWords() async throws {
        let d = try Desk(), a = try await d.connect(.youtube), poster = d.poster, p = try await staged(d)
        try await d.accounts.setAgentRule(a.id, AgentRule(posts: .whenAsked))
        try await refused(d, poster, [p.id], "withoutLook")
        _ = try await post(d, poster, [p.id], asked: "stage and post it", withoutLook: true)
        #expect(try await d.settled(poster, p.id).parts[0].state == .posted)
    }

    /// B5f and B5g: the window says no while the person has something to decide in the draft, at once or after the files were read.
    @Test(arguments: [1, 2]) func notWhileThePersonHasToDecide(at turn: Int) async throws {
        actor Window { var asked = 0; func ask() -> Int { asked += 1; return asked } }
        let d = try Desk(), a = try await d.connect(.youtube), poster = d.poster, p = try await staged(d), window = Window(), calls = await d.fake.calls.count
        try await d.accounts.setAgentRule(a.id, AgentRule(posts: .whenAsked))
        let editor = try await MainActor.run { EditorRuntime(settings: try UserSettingsStore(directory: d.folder)).editor }
        let tool = PostTools.send(poster) { ids in
            #expect(ids == [p.id])
            if await window.ask() == turn { throw EditorError(.conflict, "not decided") }
        }
        await #expect { _ = try await tool.call(editor, arguments: .object(["ids": .array([.string(p.id)]), "asked": .string("post it"), "withoutLook": .bool(true)])) }
            throws: { ($0 as? EditorError)?.message == "not decided" }
        #expect(await window.asked == turn)
        #expect(try d.accounts.agentPosts(a.id).isEmpty && d.posts.post(p.id) == p)
        #expect(await d.fake.calls.count == calls)
        #expect(await !poster.isSending)
    }

    @Test func neverToMorePeopleThanAllowed() async throws {
        let d = try Desk(), a = try await d.connect(.youtube), poster = d.poster
        for (n, (most, who, at, goes)) in ([(.private, .private, nil, true), (.private, .unlisted, nil, false), (.private, .public, nil, false), (.unlisted, .unlisted, nil, true),
                                      (.unlisted, .public, nil, false), (.public, .public, nil, true), (.private, nil, nil, false),
                                      // Private for now, and public later all the same.
                                      (.unlisted, .private, Date().addingTimeInterval(86_400), false)] as [(Privacy, Privacy?, Date?, Bool)]).enumerated() {
            try await d.accounts.setAgentRule(a.id, AgentRule(posts: .whenAsked, upTo: most, perDay: 20))
            let p = try await staged(d, name: "film \(n)", bytes: 100 + n) { ($0.parts[0].privacy, $0.parts[0].publishAt) = (who, at) }
            if goes {
                _ = try await post(d, poster, [p.id], withoutLook: true)
                #expect(try await d.settled(poster, p.id).parts[0].state == .posted)
            } else { try await refused(d, poster, [p.id], withoutLook: true, "\(most.rawValue) at most") }
        }
    }

    @Test func noMoreInADayThanAllowed() async throws {
        let d = try Desk(), a = try await d.connect(.youtube), poster = d.poster
        try await d.accounts.setAgentRule(a.id, AgentRule(posts: .whenAsked, perDay: 3))
        var all: [Post] = []
        for n in 0..<5 { all.append(try await staged(d, name: "film \(n)", bytes: 100 + n) { $0.title = "Film \(n)" }) }
        // Several at once count each, and none goes when one is too many.
        try await refused(d, poster, all.prefix(4).map(\.id), withoutLook: true, "Film 3: agents may post 3 in 24 hours")
        _ = try await post(d, poster, all.prefix(2).map(\.id), withoutLook: true)
        for p in all.prefix(2) { _ = try await d.settled(poster, p.id) }
        // At the same moment, only one gets the last place.
        let (third, fourth) = (all[2].id, all[3].id)
        async let x = try? post(d, poster, [third], withoutLook: true)
        async let y = try? post(d, poster, [fourth], withoutLook: true)
        let went = await [x, y].compactMap { $0 }.count
        #expect(went == 1)
        _ = try await d.settled(poster, all[2].id)
        // Another start of the app still knows, and signing in again changes nothing.
        try await d.connect(.youtube)
        #expect(try d.book.account(a.id)?.agents?.perDay == 3)
        try await refused(d, d.poster, [all[4].id], withoutLook: true, "3 went out")
        #expect(await d.fake.out.count == 3)
        // The person is not held to it.
        let last = try d.posts.post(all[4].id)
        try await poster.send(last)
        let mine = try await d.settled(poster, last.id)
        #expect(mine.parts[0].state == .posted && mine.sentBy == nil)
        // A day later there is room again.
        #expect(try d.accounts.agentPosts(a.id, now: Date().addingTimeInterval(86_401)).isEmpty)
    }

    @Test func oneAccountWithoutLeaveStopsAll() async throws {
        let d = try Desk(), a = try await d.connect(.youtube), poster = d.poster
        try await d.connect(.instagram)
        try await d.accounts.setAgentRule(a.id, AgentRule(posts: .whenAsked, upTo: .public))
        let both = try await d.draft([.youtube, .instagram], file: try await d.film()), one = try await staged(d, name: "other", bytes: 300)
        try d.posts.save(draft: both)
        try await refused(d, poster, [both.id], withoutLook: true, "Instagram")
        try await refused(d, poster, [one.id, both.id], withoutLook: true, "Instagram")
        #expect(try d.posts.post(one.id).isDraft)
    }

    @Test func aVideoThatIsThereIsNotPostedAgain() async throws {
        let d = try Desk(), a = try await d.connect(.youtube), poster = d.poster, p = try await staged(d)
        try await d.accounts.setAgentRule(a.id, AgentRule(posts: .whenAsked))
        _ = try await post(d, poster, [p.id], withoutLook: true)
        _ = try await d.settled(poster, p.id)
        var again = p
        (again.id, again.parts[0].id) = (Post.newID(), "part_again")
        try d.posts.save(draft: again)
        try await refused(d, poster, [again.id], withoutLook: true, "was sent to YouTube")
        // Neither as a copy, nor after the person stopped it.
        let copy = d.folder.appendingPathComponent("copy.mp4").path
        try FileManager.default.copyItem(atPath: p.parts[0].file, toPath: copy)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: copy)
        var other = try await d.draft(file: copy)
        other.parts[0].bytes = nil
        try d.posts.save(draft: other)
        for state in [Part.State.posted, .stopped, .failed] {
            try d.posts.update(p.id, p.parts[0].id) { $0.state = state }
            try await refused(d, poster, [again.id], withoutLook: true, "was sent to YouTube")
            try await refused(d, poster, [other.id], withoutLook: true, "was sent to YouTube")
        }
        // Two copies in one go neither.
        let x = try await staged(d, name: "x", bytes: 500), y = try await staged(d, name: "y", bytes: 500)
        try await refused(d, poster, [x.id, y.id], withoutLook: true, "the same video twice")
    }

    @Test func leaveEndsWithTheSignIn() async throws {
        let d = try Desk(), a = try await d.connect(.youtube), poster = d.poster, p = try await staged(d)
        try await d.accounts.setAgentRule(a.id, AgentRule(posts: .whenAsked))
        _ = try await d.accounts.signOut(a.id)
        #expect(d.secrets.names == ["app.youtube"])
        try await d.connect(.youtube)
        #expect(try d.book.account(a.id)?.agents == nil)
        try await refused(d, poster, [p.id], withoutLook: true, "does not let agents post")
    }

    /// While the files are read, the person changes the draft or throws it away.
    @Test(arguments: [true, false]) func whatThePersonDoesMeanwhileCounts(_ discards: Bool) async throws {
        let d = try Desk(), a = try await d.connect(.youtube), poster = d.poster, p = try await staged(d)
        try await d.accounts.setAgentRule(a.id, AgentRule(posts: .whenAsked))
        await #expect(throws: (any Error).self) {
            try await poster.send([p]) { _ in
                if discards { try d.posts.discard(p.id) } else { try d.posts.edit(draft: p.id) { $0.caption = "Not this" } }
                try poster.assumeIsolated { try $0.allow([p], withoutLook: true) }
            }
        }
        #expect(await !poster.isSending)
        #expect(await d.fake.out.isEmpty)
        #expect((try? d.posts.post(p.id))?.caption == (discards ? nil : "Not this"))
    }

    /// What the person was still typing is written before the last look at the draft.
    @Test func whatIsStillBeingTypedCounts() async throws {
        let d = try Desk(), a = try await d.connect(.youtube), poster = d.poster, p = try await staged(d), posts = d.posts, times = Times()
        try await d.accounts.setAgentRule(a.id, AgentRule(posts: .whenAsked))
        await #expect(throws: EditorError.self) {
            _ = try await poster.send([p.id], by: "claude", asked: "post it", withoutLook: true) { if await times.next() == 2 { try? posts.edit(draft: p.id) { $0.caption = "Not this" } } }
        }
        #expect(await d.fake.out.isEmpty)
        #expect(try posts.post(p.id).caption == "Not this")
    }
    private actor Times { var n = 0; func next() -> Int { n += 1; return n } }

    /// The person takes it back while the files are read.
    @Test func aChangeOfMindCounts() async throws {
        let d = try Desk(), a = try await d.connect(.youtube), poster = d.poster, p = try await staged(d)
        try await d.accounts.setAgentRule(a.id, AgentRule(posts: .whenAsked))
        await #expect(throws: (any Error).self) {
            try await poster.send([p]) { _ in throw EditorError(.conflict, "no") }
        }
        #expect(try d.posts.post(p.id).isDraft)
        #expect(await !poster.isSending)
        #expect(try d.accounts.agentPosts(a.id).isEmpty)
    }

    /// A draft's file that claims an upload under way starts from nothing.
    @Test func aDraftBringsNoUploadWithIt() async throws {
        let d = try Desk(), poster = d.poster
        try await d.connect(.instagram)
        let p = try await staged(d, .instagram) { ($0.parts[0].remote, $0.parts[0].committed, $0.parts[0].link) = ("container_9", true, "https://example.com") }
        try await poster.send([p])
        let done = try await d.settled(poster, p.id)
        #expect(done.parts[0].state == .posted && done.parts[0].remote != "container_9")
        #expect(await d.fake.out.count == 1)
    }

    @MainActor @Test func aLookTakesTwoSecondsAndSomebodyThere() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        var p = try await staged(d)
        let eyes = Onlooker(d.accounts), t = Date()
        func look(_ s: Double, front: Bool = true, full: Bool = true, input: Double) -> Bool {
            eyes.look(at: [p], inFront: front, inFull: full, changed: .distantPast, input: t.addingTimeInterval(input), now: t.addingTimeInterval(s))
            return eyes.has(p)
        }
        #expect(!look(0, input: 0))
        #expect(!look(1.5, input: 0))
        // Behind another window it starts over.
        #expect(!look(2, front: false, input: 0))
        #expect(!look(3, input: 0))
        #expect(!look(4.5, input: 0))
        // Used before it came up, the mouse says nothing about who is there now.
        #expect(!look(5, input: 1.5))
        #expect(!look(6, full: false, input: 5.5))
        #expect(look(7, input: 5.5))
        #expect(try d.accounts.hasSeen(p))
        // Another start of the app still knows.
        #expect(Onlooker(d.accounts).has(p))
        // Changed, it is another one. Nobody has touched the Mac for a while.
        p.title = "Another"
        #expect(!look(100, input: 0))
        #expect(!look(110, input: 0))
        #expect(try !d.accounts.hasSeen(p))
        // Somebody comes back.
        #expect(look(111, input: 110.5))
        #expect(try d.accounts.hasSeen(p))
    }

    /// What a tool does to the window starts the look over, whatever was touched before.
    @MainActor @Test func aToolsChangeAsksForANewLook() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let p = try await staged(d), eyes = Onlooker(d.accounts), t = Date()
        func look(_ s: Double, full: Bool = true, changed: Double, input: Double) -> Bool {
            eyes.look(at: [p], inFront: true, inFull: full, changed: t.addingTimeInterval(changed), input: t.addingTimeInterval(input), now: t.addingTimeInterval(s))
            return eyes.has(p)
        }
        // In front with its beginning only, and the person there.
        #expect(!look(0, full: false, changed: -5, input: 0))
        #expect(!look(4, full: false, changed: -5, input: 3))
        // A tool makes the window taller, so that all of it fits. Nobody touches anything.
        #expect(!look(5, changed: 4.5, input: 3))
        #expect(!look(60, changed: 4.5, input: 3))
        // Somebody does, but two seconds have not gone by since a change.
        #expect(!look(61, changed: 60, input: 60.5))
        #expect(look(62.1, changed: 60, input: 60.5))
    }
    @Test func agentsAreToldWhereTheyStand() async throws {
        let d = try Desk(), a = try await d.connect(.youtube)
        let editor = try await MainActor.run { EditorRuntime(settings: try UserSettingsStore(directory: d.folder)).editor }
        let list = try #require(PostTools.make(settings: d.folder).first { $0.name == "account.list" })
        func may() async throws -> JSONValue? {
            try await list.call(editor, arguments: nil)["platforms"]?.arrayValue?.first { $0["platform"]?.stringValue == "youtube" }?["accounts"]?.arrayValue?.first?["agents"]
        }
        #expect(try await may() == .object(["posts": .string("never")]))
        try await d.accounts.setAgentRule(a.id, AgentRule(posts: .afterLook, upTo: .unlisted, perDay: 1))
        #expect(try await may() == .object(["posts": .string("afterLook"), "upTo": .string("unlisted"), "perDay": .number(1)]))
        // None of the tools other programs get can post, and none changes the rule.
        #expect(!PostTools.make(settings: d.folder).contains { $0.name == "post.send" })
    }
}
