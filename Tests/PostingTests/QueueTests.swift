import EditorCore
import EditorKit
import Foundation
import Testing
@testable import Posting

/// Several videos at once: a Short beside the long one, a queue, and a time to go public.
@Suite struct QueueTests {
    /// A post of one file each to YouTube.
    private func posts(_ d: Desk, _ n: Int, bytes: Int = 0) async throws -> [Post] {
        var all: [Post] = []
        for i in 1...n {
            var p = try await d.draft(file: try await d.film("film\(i)", bytes: bytes))
            (p.title, p.queue) = ("Video \(i)", i)
            try d.posts.save(draft: p)
            all.append(p)
        }
        return all
    }

    private func until(_ what: () async throws -> Bool) async throws {
        for _ in 0..<4000 { if try await what() { return }; try await Task.sleep(nanoseconds: 5_000_000) }
        Issue.record("it never came to that")
    }

    @Test func aShortAndALongVideoGoInOnePost() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let wide = try await d.film("wide", tall: false), tall = try await d.film("tall"), poster = d.poster
        var post = try await d.draft([.youtube, .youtube], file: wide)
        let short = try await VideoFile.read(tall)
        (post.parts[1].file, post.parts[1].fingerprint, post.parts[1].title, post.parts[1].privacy) = (tall, short.fingerprint, "Harbor in ten seconds", .unlisted)
        try await poster.send(post)
        let parts = try await d.settled(poster, post.id).parts
        #expect(parts.map(\.state) == [.posted, .posted], "\(parts)")
        #expect(Set(parts.map(\.link)).count == 2)
        let out = await d.fake.out
        #expect(out.map(\.title) == ["Harbor at six", "Harbor in ten seconds"] && out.map(\.privacy) == ["private", "unlisted"])
        #expect(out.map(\.bytes) == [try Data(contentsOf: URL(fileURLWithPath: wide)), try Data(contentsOf: URL(fileURLWithPath: tall))])
    }

    /// Two of one title on their way together are each found again, never taken for the other.
    @Test func aLostAnswerDoesNotMixUpTheTwo() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let wide = try await d.film("wide", tall: false), tall = try await d.film("tall"), poster = d.poster
        var post = try await d.draft([.youtube, .youtube], file: wide)
        (post.parts[1].file, post.parts[1].fingerprint) = (tall, try await VideoFile.read(tall).fingerprint)
        await d.fake.set { $0.lose = ("PUT", 40) }
        try await poster.send(post)
        #expect(try await d.settled(poster, post.id).parts.allSatisfy { $0.state == .unsure })
        await d.fake.set { ($0.lose.times, $0.forgetful) = (0, true) }
        for p in post.parts { try await poster.retry(post.id, p.id) }
        let parts = try await d.settled(poster, post.id).parts
        #expect(parts.map(\.state) == [.posted, .posted] && Set(parts.map(\.remote)).count == 2, "\(parts)")
        #expect(await d.fake.out.count == 2)
    }

    @Test func eachCardGetsTheFileOfItsShape() async throws {
        let d = try Desk(), wide = try await VideoFile.read(try await d.film("wide", tall: false)), tall = try await VideoFile.read(try await d.film("tall"))
        var p = Post(parts: [Part(platform: .youtube, account: "a", file: ""), Part(platform: .youtube, account: "a", file: ""), Part(platform: .instagram, account: "b", file: "")])
        for i in p.parts.indices { p.parts[i].file = p.parts[i].platform.pick([tall, wide], for: p.parts[i], of: p)?.path ?? "" }
        #expect(p.parts.map(\.file) == [wide.path, tall.path, tall.path])
        // Nor does the first card take the second one's when its own is gone.
        p.parts[0].file = ""
        #expect(p.parts[0].platform.pick([tall], for: p.parts[0], of: p) == nil)
        p.parts[0].file = wide.path
        // One video is never given to two cards.
        #expect(p.parts[1].platform.pick([wide], for: p.parts[1], of: p) == nil)
    }

    @Test func aQueueGoesUpOneAfterTheOtherInItsOrder() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        try await d.connect(.instagram)
        var all = try await posts(d, 4)
        // Another platform does not wait for YouTube.
        var insta = try await d.draft([.instagram], file: try await d.film("reel"))
        insta.queue = 5
        try d.posts.save(draft: insta)
        all.append(insta)
        #expect(d.posts.queue().map(\.id) == all.map(\.id))
        await d.fake.set { $0.hold = "PUT" }
        let poster = d.poster
        try await poster.send(all)
        #expect(d.posts.queue().isEmpty)
        try await until { try d.posts.post(insta.id).parts[0].state == .posted }
        try await until { await d.fake.held > 0 }
        #expect(await d.fake.held == 1, "more than one goes up at a time")
        #expect(try all.dropLast().map { try d.posts.post($0.id).parts[0].isInLine } == [false, true, true, true])
        #expect(await poster.isUploading)
        // One is taken out of the line; the others keep their places.
        await poster.stop(all[1].parts[0].id)
        try await until { try d.posts.post(all[1].id).parts[0].state == .stopped }
        await d.fake.set { $0.hold = "" }
        for p in all { _ = try await d.settled(poster, p.id) }
        #expect(await d.fake.out.filter { $0.platform == .youtube }.map(\.title) == ["Video 1", "Video 3", "Video 4"])
        // And goes with a click.
        try await poster.retry(all[1].id, all[1].parts[0].id)
        #expect(try await d.settled(poster, all[1].id).parts[0].state == .posted)
        #expect(await d.fake.out.count == 5)
    }

    @Test func oneThatFailsHoldsNobodyUp() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let all = try await posts(d, 3), poster = d.poster
        await d.fake.set { $0.block = ("POST /upload", 4) }
        try await poster.send(all)
        for p in all { _ = try await d.settled(poster, p.id) }
        #expect(try all.map { try d.posts.post($0.id).parts[0].state } == [.failed, .posted, .posted])
    }

    @Test func oneThatCannotGoKeepsAllOfThem() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        var all = try await posts(d, 3)
        let poster = d.poster
        all[2].title = ""
        await #expect(throws: EditorError.self) { try await poster.send(all) }
        // The same video from two posts.
        all[2] = all[0]
        await #expect(throws: EditorError.self) { try await poster.send(all) }
        (all[2].id, all[2].title) = (Post.newID(), "Again")
        await #expect(throws: EditorError.self) { try await poster.send(all) }
        await #expect(throws: EditorError.self) { try await poster.send([Post]()) }
        #expect(d.posts.queue().count == 3)
        #expect(await d.fake.out.isEmpty)
    }

    @Test func aQueueDoesNotGoOnByItselfAfterARestart() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let all = try await posts(d, 3)
        // As the app leaves them when it is gone in the middle.
        for var p in all {
            (p.queue, p.parts[0].state, p.parts[0].sent) = (nil, .sending, Date())
            try await d.poster.approve(p)
            try d.posts.write(p)
        }
        let later = d.poster
        await later.pickUp()
        for p in all { #expect(try await d.settled(later, p.id).parts[0].state == .stopped) }
        #expect(await d.fake.out.isEmpty)
        for p in all { try await later.retry(p.id, p.parts[0].id) }
        for p in all { #expect(try await d.settled(later, p.id).parts[0].state == .posted) }
        #expect(await d.fake.out.map(\.title) == ["Video 1", "Video 2", "Video 3"])
    }

    /// Whatever is chosen after whatever, only that is kept.
    @Test func whoCanSeeItIsKeptWhole() async throws {
        let d = try Desk(), at = Date(timeIntervalSince1970: 4_000_000_000)
        try await d.connect(.youtube)
        let post = try await posts(d, 1)[0], id = post.parts[0].id
        let choices: [(Privacy, Date?)] = [(.private, nil), (.unlisted, nil), (.public, nil), (.public, at)]
        for a in choices {
            for b in choices {
                for c in [a, b] { try d.posts.edit(draft: post.id) { $0.show(id, to: c.0, from: c.1) } }
                let p = try d.posts.post(post.id).parts[0]
                #expect(p.privacy == b.0 && p.publishAt == b.1, "\(a) then \(b): \(p)")
            }
        }
    }

    @Test func oneClickGoesOnOnlyWithWhatIsLeft() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let all = try await posts(d, 4), poster = d.poster
        // No connection for the first; the second is stopped, the third deleted on YouTube, and the fourth fails and goes out from another post.
        await d.fake.set { $0.block = ("POST /upload", 4) }
        try await poster.send([all[0]])
        _ = try await d.settled(poster, all[0].id)
        await d.fake.set { $0.hold = "POST /upload" }
        try await poster.send([all[1]])
        try await until { await d.fake.held > 0 }
        await poster.stop(all[1].parts[0].id)
        // Only then does the line go on, or the upload could be through before it is stopped.
        #expect(try await d.settled(poster, all[1].id).parts[0].state == .stopped)
        await d.fake.set { $0.hold = "" }
        await d.fake.set { $0.state = "deleted" }
        try await poster.send([all[2]])
        #expect(try await d.settled(poster, all[2].id).parts[0].state == .failed)
        await d.fake.set { ($0.state, $0.block) = ("processed", ("POST /upload", 4)) }
        try await poster.send([all[3]])
        #expect(try await d.settled(poster, all[3].id).parts[0].passes == true)
        #expect(d.posts.all().goOn(since: .distantPast).map(\.post.title) == ["Video 1", "Video 2", "Video 4"])
        var again = all[3]
        (again.id, again.parts[0].id) = (Post.newID(), "part_again")
        try await poster.send([again])
        #expect(try await d.settled(poster, again.id).parts[0].state == .posted)
        #expect(d.posts.all().goOn(since: .distantPast).map(\.post.title) == ["Video 1", "Video 2"])
        #expect(d.posts.all().goOn(since: Date().addingTimeInterval(60)).isEmpty)
    }

    @Test func aCopiedPostIsNotSent() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let all = try await posts(d, 2), poster = d.poster
        var copy = all[1]
        copy.parts[0].id = all[0].parts[0].id
        await #expect(throws: EditorError.self) { try await poster.send([all[0], copy]) }
        #expect(await d.fake.out.isEmpty)
        // Nor after the other one is out.
        try await poster.send(all[0])
        _ = try await d.settled(poster, all[0].id)
        await #expect(throws: EditorError.self) { try await poster.send(copy) }
        #expect(await d.fake.out.count == 1)
    }

    @Test func aVideoWithATimeStaysPrivateUntilThen() async throws {
        for kept in [true, false] {
            let d = try Desk()
            try await d.connect(.youtube)
            var post = try await d.draft(file: try await d.film())
            let at = Date(timeIntervalSince1970: ((Date().timeIntervalSince1970 + 86_400) / 60).rounded() * 60), poster = d.poster
            (post.parts[0].privacy, post.parts[0].publishAt) = (.public, at)
            await d.fake.set { $0.dropsTime = !kept }
            try await poster.send(post)
            let part = try await d.settled(poster, post.id).parts[0], out = try #require(await d.fake.out.first)
            #expect(out.privacy == "private" && out.publishAt == (kept ? at.ISO8601Format() : nil))
            #expect(part.state == .posted && part.publishAt == at && (part.message == nil) == kept, "\(part)")
        }
    }

    /// The upload was half there when the time passed.
    @Test func aTimeThatPassesDuringAStopStopsTheRest() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        var post = try await d.draft(file: try await d.film(bytes: 20 << 20))
        let poster = d.poster
        await d.fake.set { $0.block = ("PUT", 40) }
        try await poster.send(post)
        post = try await d.settled(poster, post.id)
        #expect(post.parts[0].state == .failed && !d.secrets.names.filter { $0.hasPrefix("upload") }.isEmpty)
        await d.fake.set { $0.block.times = 0 }
        (post.parts[0].privacy, post.parts[0].publishAt) = (.public, Date(timeIntervalSince1970: 1_000_000))
        try await poster.approve(post)
        try d.posts.write(post)
        try await poster.retry(post.id, post.parts[0].id)
        let part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .failed && part.message?.contains("has passed") == true && part.passes == false, "\(part)")
        #expect(await d.fake.out.isEmpty)
    }

    @Test func aTimeThatPassedNeverPublishes() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        var post = try await d.draft(file: try await d.film())
        let poster = d.poster
        (post.parts[0].privacy, post.parts[0].publishAt) = (.public, Date().addingTimeInterval(-60))
        await #expect(throws: EditorError.self) { try await poster.send(post) }
        // Approved in time, and gone on with too late.
        (post.parts[0].state, post.parts[0].sent) = (.stopped, Date())
        try await poster.approve(post)
        try d.posts.write(post)
        // As the file has it, in whole seconds.
        try await poster.retry(post.id, post.parts[0].id)
        let part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .failed && part.message?.contains("has passed") == true, "\(part)")
        #expect(await d.fake.out.isEmpty)
        // A time for a video that stays private makes no sense.
        (post.parts[0].state, post.parts[0].privacy, post.parts[0].publishAt) = (.draft, .private, Date().addingTimeInterval(9000))
        #expect(Platform.youtube.checks(post.parts[0], of: post, file: nil, account: nil).contains { $0.stops && $0.text.contains("set time") })
    }

    /// Posts approved before there were titles and times of their own still go on.
    @Test func whatWasApprovedBeforeStaysApproved() {
        var p = Part(id: "part_1", platform: .youtube, account: "youtube:UC_lantern", file: "/films/wide.mp4", privacy: .private)
        (p.accountName, p.fingerprint, p.bytes) = ("Lantern", "10-20-30", 1000)
        var post = Post(title: "Harbor at six", caption: "First light", parts: [p])
        let before = post.content
        #expect(before == "7cb8c70792ac569c60b3c16a0b66f9de98265b75af2c23b0c7312fea36c1754d")
        var seen: Set<String> = [before]
        for edit in [{ $0.title = "" }, { $0.title = "Other" }, { $0.publishAt = Date(timeIntervalSince1970: 9) }, { $0.publishAt = Date(timeIntervalSince1970: 10) }] as [(inout Part) -> Void] {
            post.parts[0] = p
            edit(&post.parts[0])
            #expect(seen.insert(post.content).inserted)
        }
    }

    @Test func anAgentFillsTheQueueAndCannotSendIt() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let agent = try await AgentPostTests.Agent(d), wide = try await d.film("wide", tall: false), tall = try await d.film("tall")
        func prepare(_ list: [[String: JSONValue]], _ more: [String: JSONValue] = [:]) async throws -> (failed: Bool, text: String, value: JSONValue) {
            try await agent.call("post_prepare", ["title": .string("Harbor"), "platforms": .array(list.map { .object($0.merging(["platform": .string("youtube")]) { a, _ in a }) })].merging(more) { $1 })
        }
        let both: [[String: JSONValue]] = [["file": .string(wide), "publishAt": .string("2099-01-31T10:00:00-08:00")], ["file": .string(tall), "title": .string("Harbor, short")]]
        let r = try await prepare(both, ["queue": .bool(true)])
        #expect(!r.failed && r.value["state"]?.stringValue == "queued", "\(r.text)")
        let id = try #require(r.value["id"]?.stringValue), post = try d.posts.post(id)
        #expect(d.posts.queue().map(\.id) == [id])
        #expect(post.parts.map(\.title) == [nil, "Harbor, short"] && post.parts.map(\.privacy) == [.public, .private])
        #expect(post.parts[0].publishAt?.ISO8601Format() == "2099-01-31T18:00:00Z")
        #expect(r.value["platforms"]?.arrayValue?.allSatisfy { $0["stops"]?.arrayValue?.isEmpty == true } == true, "\(r.text)")
        // Prepared again it keeps its place, unless it is taken out.
        #expect(try await prepare(both, ["id": .string(id)]).value["state"]?.stringValue == "queued")
        #expect(try await prepare(both, ["id": .string(id), "queue": .bool(false)]).value["state"]?.stringValue == "draft")
        #expect(d.posts.queue().isEmpty)
        for wrong in [["publishAt": .string("tomorrow")], ["publishAt": .string("2099-01-31T10:00:00Z"), "privacy": .string("private")], ["platform": .string("instagram"), "title": .string("x")]] as [[String: JSONValue]] {
            #expect(try await prepare([["file": .string(tall)].merging(wrong) { $1 }]).failed, "\(wrong)")
        }
        #expect(try await prepare([["file": .string(tall)], ["file": .string(tall)]]).failed)
        let poster = d.poster
        await poster.pickUp()
        #expect(await d.fake.out.isEmpty)
    }
}
