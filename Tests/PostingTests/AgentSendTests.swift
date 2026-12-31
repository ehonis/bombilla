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

    private func staged(_ d: Desk, _ platform: Platform = .youtube, name: String = "film", _ change: (inout Post) -> Void = { _ in }) async throws -> Post {
        var p = try await d.draft([platform], file: try await d.film(name))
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

    @Test func neverToMorePeopleThanAllowed() async throws {
        let d = try Desk(), a = try await d.connect(.youtube), poster = d.poster
        for (most, who, at, goes) in [(.private, .private, nil, true), (.private, .unlisted, nil, false), (.private, .public, nil, false), (.unlisted, .unlisted, nil, true),
                                      (.unlisted, .public, nil, false), (.public, .public, nil, true), (.private, nil, nil, false),
                                      // Private for now, and public later all the same.
                                      (.unlisted, .private, Date().addingTimeInterval(86_400), false)] as [(Privacy, Privacy?, Date?, Bool)] {
            try await d.accounts.setAgentRule(a.id, AgentRule(posts: .whenAsked, upTo: most, perDay: 20))
            let p = try await staged(d, name: UUID().uuidString) { ($0.parts[0].privacy, $0.parts[0].publishAt) = (who, at) }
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
        for n in 0..<5 { all.append(try await staged(d, name: "film \(n)") { $0.title = "Film \(n)" }) }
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
        let both = try await d.draft([.youtube, .instagram], file: try await d.film()), one = try await staged(d, name: "other")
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
        try await refused(d, poster, [again.id], withoutLook: true, "has this video already")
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

    @MainActor @Test func aLookTakesTwoSecondsAndSomebodyThere() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        var p = try await staged(d)
        let eyes = Onlooker(d.accounts), t = Date()
        func look(_ s: Double, front: Bool = true, input: Double) -> Bool {
            eyes.look(at: [p], inFront: front, input: t.addingTimeInterval(input), now: t.addingTimeInterval(s))
            return eyes.has(p)
        }
        #expect(!look(0, input: 0))
        #expect(!look(1.5, input: 0))
        // Behind another window it starts over.
        #expect(!look(2, front: false, input: 0))
        #expect(!look(3, input: 0))
        #expect(!look(4.5, input: 0))
        #expect(look(5, input: 0))
        #expect(try d.accounts.hasSeen(p))
        // Changed, it is another one. Nobody has touched the Mac for a while.
        p.title = "Another"
        #expect(!look(100, input: 0))
        #expect(!look(110, input: 0))
        #expect(try !d.accounts.hasSeen(p))
        // Somebody comes back.
        #expect(look(111, input: 110.5))
        #expect(try d.accounts.hasSeen(p))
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
