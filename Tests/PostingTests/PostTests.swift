import AVFoundation
import EditorCore
import EditorKit
import Foundation
import MCPServer
import MediaEngine
import Testing
@testable import Posting

extension Desk {
    var posts: PostBook { PostBook(directory: folder) }

    /// A tall or wide test film; `bytes` pads the file so it goes up in several pieces.
    func film(_ name: String = "film", tall: Bool = true, seconds: Int = 4, bytes: Int = 0) async throws -> String {
        let url = folder.appendingPathComponent("\(name).mp4")
        try await Films.all.film(tall: tall, seconds: seconds).write(to: url)
        if bytes > 0 {
            // A `free` box at the end: any reader skips it.
            var box = Data(withUnsafeBytes(of: UInt32(bytes).bigEndian, Array.init)) + Data("free".utf8)
            // In blocks, each of another value: byte by byte takes seconds in a debug build.
            for i in 0...(bytes / 1000) { box.append(Data(repeating: UInt8(truncatingIfNeeded: i), count: min(1000, bytes - box.count))) }
            let f = try FileHandle(forWritingTo: url)
            try f.seekToEnd()
            try f.write(contentsOf: box)
            try f.close()
        }
        return url.path
    }

    func draft(_ platforms: [Platform] = [.youtube], file: String) async throws -> Post {
        var post = Post(title: "Harbor at six", caption: "First light")
        for p in platforms {
            var part = Part(platform: p, account: try book.accounts().first { $0.platform == p }?.id, file: file)
            let f = try await VideoFile.read(file)
            (part.fingerprint, part.bytes) = (f.fingerprint, f.bytes)
            post.parts.append(part)
        }
        return post
    }

    /// Waits until nothing is on its way.
    func settled(_ poster: Poster, _ id: String) async throws -> Post {
        for _ in 0..<6000 {
            if await !poster.isSending { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        return try posts.post(id)
    }

    var poster: Poster { Poster(accounts: accounts, book: posts, pace: 0.001) }
}

/// Encodes each shape once. Forty tests that each want an encoder are too many for a small machine.
private actor Films {
    static let all = Films()
    private var made: [String: Task<Data, Error>] = [:]

    func film(tall: Bool, seconds: Int) async throws -> Data {
        let key = "\(tall) \(seconds)", t = made[key] ?? Task { try await Self.encode(tall, seconds) }
        made[key] = t
        return try await t.value
    }

    private static func encode(_ tall: Bool, _ seconds: Int) async throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("film-\(UUID().uuidString).mp4"), w = try AVAssetWriter(outputURL: url, fileType: .mp4)
        defer { try? FileManager.default.removeItem(at: url) }
        w.shouldOptimizeForNetworkUse = true
        let size = tall ? (360, 640) : (640, 360)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.0, AVVideoHeightKey: size.1])
        let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        w.add(input)
        w.startWriting()
        w.startSession(atSourceTime: .zero)
        var b: CVPixelBuffer?
        CVPixelBufferCreate(nil, size.0, size.1, kCVPixelFormatType_32BGRA, nil, &b)
        for i in 0..<(seconds * 30) {
            while !input.isReadyForMoreMediaData, w.status == .writing { try await Task.sleep(nanoseconds: 1_000_000) }
            guard pixels.append(b!, withPresentationTime: CMTime(value: Int64(i), timescale: 30)) else { break }
        }
        input.markAsFinished()
        await w.finishWriting()
        guard w.status == .completed else { throw EditorError(.io, "the test film was not written: \(w.error?.localizedDescription ?? "no reason")") }
        return try Data(contentsOf: url)
    }
}

@Suite struct YouTubePostTests {
    @Test func aVideoGoesUpWholeAndPrivate() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let file = try await d.film(bytes: 20 << 20), poster = d.poster, post = try await d.draft(file: file)
        #expect(post.parts[0].privacy == .private)
        try await poster.send(post)
        let part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .posted && part.link == "https://www.youtube.com/watch?v=yt1", "\(part)")
        #expect(await d.fake.out == [.init(platform: .youtube, title: "Harbor at six", caption: "First light", privacy: "private", bytes: try Data(contentsOf: URL(fileURLWithPath: file)))])
        #expect(d.secrets.names.filter { $0.hasPrefix("upload") }.isEmpty)
        // Sent once is sent.
        await #expect(throws: EditorError.self) { try await poster.send(post) }
        #expect(await d.fake.out.count == 1)
    }

    /// Wherever the line drops, one video comes of it, with every byte in place.
    @Test(arguments: ["POST /upload", "PUT piece", "PUT last", "PUT ask", "GET /youtube/v3/videos"], [1, 3, 40]) func aLostAnswerNeverMakesTwo(_ what: String, _ times: Int) async throws {
        for arrives in [true, false] {
            let d = try Desk()
            try await d.connect(.youtube)
            let file = try await d.film(bytes: 20 << 20), poster = d.poster, post = try await d.draft(file: file)
            await d.fake.set { if arrives { $0.lose = (what, times) } else { $0.block = (what, times) } }
            try await poster.send(post)
            var part = try await d.settled(poster, post.id).parts[0]
            await d.fake.set { ($0.lose.times, $0.block.times) = (0, 0) }
            // Not known, then looked for, then sent again: a click each.
            #expect(part.state != .failed || !part.committed)
            for _ in 0..<5 where part.state.canRetry {
                try await poster.retry(post.id, part.id)
                part = try await d.settled(poster, post.id).parts[0]
            }
            if part.state == .processing {
                await poster.refresh()
                part = try await d.settled(poster, post.id).parts[0]
            }
            #expect(part.state == .posted, "\(what) \(times) \(arrives): \(part)")
            #expect(await d.fake.out.map(\.bytes) == [try Data(contentsOf: URL(fileURLWithPath: file))], "\(what) \(times) \(arrives)")
        }
    }

    @Test func anUploadYouTubeForgotIsLookedForBeforeItGoesAgain() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let poster = d.poster, post = try await d.draft(file: try await d.film())
        // The end arrives, every later answer is lost, and the app is closed.
        await d.fake.set { $0.lose = ("PUT", 40) }
        try await poster.send(post)
        var part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .unsure && part.message?.contains("may have arrived") == true, "\(part)")
        await d.fake.set { ($0.lose.times, $0.forgetful, $0.unlisted) = (0, true, true) }
        try await poster.retry(post.id, part.id)
        part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .unsure && part.message?.contains("YouTube Studio") == true)
        // Asked again once the channel lists it, it is found.
        await d.fake.set { $0.unlisted = false }
        try await poster.retry(post.id, part.id)
        part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .posted)
        #expect(await d.fake.out.count == 1)
    }

    @Test func aVideoOfTheSameNameIsNotTakenForThisOne() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let poster = d.poster
        // Another cut, posted under the same title just now.
        let other = try await d.draft(file: try await d.film("other", seconds: 5, bytes: 9 << 20))
        try await poster.send(other)
        #expect(try await d.settled(poster, other.id).parts[0].state == .posted)
        var post = try await d.draft(file: try await d.film())
        (post.parts[0].state, post.parts[0].committed, post.parts[0].sent) = (.unsure, true, Date())
        try await poster.approve(post)
        try d.posts.write(post)
        try await poster.retry(post.id, post.parts[0].id)
        var part = try await d.settled(poster, post.id).parts[0]
        // Known to be the other post's.
        #expect(part.state == .unsure && part.link == nil, "\(part)")
        // Posted from somewhere else, it is shown to the person, who decides.
        try FileManager.default.removeItem(at: d.posts.folder.appendingPathComponent(other.id + ".json"))
        try await poster.retry(post.id, part.id)
        part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .unsure && part.link?.hasSuffix("yt1") == true, "\(part)")
        #expect(await d.fake.out.count == 1)
    }

    /// Not being able to ask about a video says nothing about the video.
    @Test func aFullQuotaNeverSendsASecondOne() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let poster = d.poster, post = try await d.draft(file: try await d.film())
        await d.fake.set { $0.overQuota = true }
        try await poster.send(post)
        var part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .processing && part.remote == "yt1" && part.message?.contains("YouTube has it") == true, "\(part)")
        try await poster.retry(post.id, part.id)
        await d.fake.set { $0.overQuota = false }
        await poster.refresh()
        part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .posted && part.message == nil, "\(part)")
        #expect(await d.fake.out.count == 1)
    }

    @Test func aVideoYouTubeTurnedDownCanGoAgain() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let poster = d.poster, post = try await d.draft(file: try await d.film())
        await d.fake.set { $0.state = "rejected" }
        try await poster.send(post)
        let part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .failed && !part.committed && part.link == nil && part.message?.contains("turned the video down") == true, "\(part)")
        await d.fake.set { $0.state = "processed" }
        try await poster.retry(post.id, part.id)
        #expect(try await d.settled(poster, post.id).parts[0].link?.hasSuffix("yt2") == true)
    }

    /// The files of posts can be written by any program. Only what the person approved goes on.
    @Test func aPostChangedOnDiskDoesNotGoOn() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let poster = d.poster, post = try await d.draft(file: try await d.film(bytes: 20 << 20))
        // Made up from nothing.
        var made = try await d.draft(file: post.parts[0].file)
        (made.parts[0].state, made.parts[0].privacy, made.parts[0].sent) = (.stopped, .public, Date())
        try d.posts.write(made)
        await #expect(throws: EditorError.self) { try await poster.retry(made.id, made.parts[0].id) }
        // Sent, stopped, and changed.
        await d.fake.set { $0.block = ("POST /upload", 4) }
        try await poster.send(post)
        #expect(try await d.settled(poster, post.id).parts[0].state == .failed)
        for change in [{ $0.title = "x" }, { $0.caption = "x" }, { $0.parts[0].privacy = .public }, { $0.parts[0].file = "/x.mp4" }, { $0.parts[0].accountName = "x" }, { $0.parts[0].bytes = 9 }] as [@Sendable (inout Post) -> Void] {
            let there = try d.posts.post(post.id)
            var other = there
            change(&other)
            try d.posts.write(other)
            await #expect(throws: EditorError.self) { try await poster.retry(post.id, post.parts[0].id) }
            try d.posts.write(there)
        }
        #expect(await d.fake.out.isEmpty)
        try await poster.retry(post.id, post.parts[0].id)
        #expect(try await d.settled(poster, post.id).parts[0].state == .posted)
        #expect(!d.secrets.names.contains { $0.hasPrefix("approved") })
    }

    /// A second click on "Check again" comes when the first has already found that nothing arrived.
    @Test func checkingNeverSends() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let poster = d.poster, post = try await d.draft(file: try await d.film())
        await d.fake.set { $0.block = ("PUT", 40) }
        try await poster.send(post)
        #expect(try await d.settled(poster, post.id).parts[0].state == .unsure)
        await d.fake.set { $0.block.times = 0 }
        for _ in 0..<3 {
            try await poster.check(post.id, post.parts[0].id)
            #expect(try await d.settled(poster, post.id).parts[0].state == .failed)
        }
        #expect(await d.fake.out.isEmpty)
    }

    @Test func onlyOneAppSends() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        var first: Poster? = Poster(accounts: d.accounts, book: d.posts, pace: 0.001, alone: true)
        let second = Poster(accounts: d.accounts, book: d.posts, pace: 0.001, alone: true), post = try await d.draft(file: try await d.film(bytes: 20 << 20))
        await d.fake.set { $0.hold = "PUT piece" }
        try await first!.send(post)
        await second.pickUp()
        #expect(try d.posts.post(post.id).parts[0].state == .sending)
        await #expect(throws: EditorError.self) { try await second.send(try await d.draft(file: post.parts[0].file)) }
        await d.fake.set { $0.hold = "" }
        #expect(try await d.settled(first!, post.id).parts[0].state == .posted)
        first = nil
        // What the first left behind is not stuck in the second.
        try d.posts.update(post.id, post.parts[0].id) { ($0.state, $0.committed) = (.sending, false) }
        for _ in 0..<200 where d.posts.hold().map({ close($0) }) == nil { try await Task.sleep(nanoseconds: 5_000_000) }
        await second.stop(post.parts[0].id)
        #expect(try d.posts.post(post.id).parts[0].state == .stopped)
        try await second.send(try await d.draft(file: post.parts[0].file))
        for _ in 0..<1000 where await second.isSending { try await Task.sleep(nanoseconds: 5_000_000) }
        #expect(await d.fake.out.count == 2)
    }

    @Test func twoThatCouldBeItAreForThePersonToTellApart() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let poster = d.poster, file = try await d.film()
        for _ in 0..<2 {
            let p = try await d.draft(file: file)
            try await poster.send(p)
            #expect(try await d.settled(poster, p.id).parts[0].state == .posted)
            try FileManager.default.removeItem(at: d.posts.folder.appendingPathComponent(p.id + ".json"))
        }
        var post = try await d.draft(file: file)
        (post.parts[0].state, post.parts[0].committed, post.parts[0].sent) = (.unsure, true, Date())
        try d.posts.write(post)
        try await poster.check(post.id, post.parts[0].id)
        let part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .unsure && part.link != nil, "\(part)")
    }

    @Test func anAnswerNobodyCanReadChangesNothing() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let poster = d.poster
        var post = try await d.draft(file: try await d.film())
        (post.parts[0].state, post.parts[0].committed, post.parts[0].remote, post.parts[0].arrived) = (.processing, true, "yt1", Date(timeIntervalSinceNow: -9999))
        try d.posts.write(post)
        await d.fake.set { $0.garbled = true }
        await poster.refresh()
        let part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .processing && part.remote == "yt1" && part.committed, "\(part)")
    }

    @Test func oneAccountIsNotSentTheVideoTwice() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let post = try await d.draft([.youtube, .youtube], file: try await d.film()), poster = d.poster
        await #expect(throws: EditorError.self) { try await poster.send(post) }
        #expect(await d.fake.out.isEmpty)
    }

    @Test func thePersonCanSayItIsNotThere() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let poster = d.poster
        var post = try await d.draft(file: try await d.film())
        (post.parts[0].state, post.parts[0].committed, post.parts[0].sent) = (.unsure, true, Date())
        try await poster.approve(post)
        try d.posts.write(post)
        try await poster.retry(post.id, post.parts[0].id, isNotThere: true)
        #expect(try await d.settled(poster, post.id).parts[0].state == .posted)
        #expect(await d.fake.out.count == 1)
    }

    @Test func aFileThatChangesIsNotSent() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let file = try await d.film(), poster = d.poster, post = try await d.draft(file: file)
        try (Data(contentsOf: URL(fileURLWithPath: file)) + Data([0])).write(to: URL(fileURLWithPath: file))
        await #expect(throws: EditorError.self) { try await poster.send(post) }
        // Changed after the click: stopped in the middle, nothing out.
        let other = try await d.film("other", bytes: 20 << 20), second = try await d.draft(file: other)
        await d.fake.set { $0.hold = "PUT piece" }
        try await poster.send(second)
        while await d.fake.held < 1 { try await Task.sleep(nanoseconds: 1_000_000) }
        try Data("x".utf8).write(to: URL(fileURLWithPath: other))
        await d.fake.set { $0.hold = "" }
        let part = try await d.settled(poster, second.id).parts[0]
        #expect(part.state == .failed && part.message?.contains("changed or moved") == true, "\(part)")
        #expect(await d.fake.out.isEmpty)
    }

    @Test func nothingGoesOnByItselfAfterARestart() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        var post = try await d.draft(file: try await d.film())
        post.parts[0].state = .sending
        let poster = d.poster, before = await d.fake.calls.count
        try await poster.approve(post)
        try d.posts.write(post)
        await poster.pickUp()
        let part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .stopped)
        #expect(await d.fake.calls.count == before)
        try await poster.retry(post.id, part.id)
        #expect(try await d.settled(poster, post.id).parts[0].state == .posted)
    }

    @Test func aStopIsAStop() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let poster = d.poster, post = try await d.draft(file: try await d.film(bytes: 20 << 20))
        await d.fake.set { $0.hold = "PUT piece" }
        try await poster.send(post)
        while await d.fake.held < 1 { try await Task.sleep(nanoseconds: 1_000_000) }
        await poster.stop(post.parts[0].id)
        #expect(try await d.settled(poster, post.id).parts[0].state == .stopped)
        #expect(await d.fake.out.isEmpty)
        await d.fake.set { $0.hold = "" }
        try await poster.retry(post.id, post.parts[0].id)
        #expect(try await d.settled(poster, post.id).parts[0].state == .posted)
        #expect(await d.fake.out.count == 1)
    }

    @Test func anEndedSignInIsShownOnTheAccount() async throws {
        let d = try Desk(), a = try await d.connect(.youtube)
        let poster = d.poster, post = try await d.draft(file: try await d.film())
        var t = try #require(try d.secrets.value("account.\(a.id)", Tokens.self))
        t.expires = Date()
        try d.secrets.set("account.\(a.id)", t)
        await d.fake.set { $0.ended = true }
        try await poster.send(post)
        #expect(try await d.settled(poster, post.id).parts[0].state == .failed)
        #expect(try d.book.account(a.id)?.state == .expired)
    }
}

@Suite struct InstagramPostTests {
    @Test func aReelGoesUpFromThisMac() async throws {
        let d = try Desk()
        try await d.connect(.instagram)
        let file = try await d.film(bytes: 3 << 20), poster = d.poster, post = try await d.draft([.instagram], file: file)
        try await poster.send(post)
        let part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .posted && part.link == "https://www.instagram.com/reel/media_1/" && part.message == nil, "\(part)")
        #expect(await d.fake.out == [.init(platform: .instagram, title: "", caption: "First light", privacy: "public", bytes: try Data(contentsOf: URL(fileURLWithPath: file)))])
        // Nothing asks Meta to fetch the video from an address.
        #expect(await d.fake.calls.contains { $0.hasPrefix("POST /ig-api-upload") })
    }

    /// Wherever the line drops, one Reel comes of it, with every byte in place.
    @Test(arguments: ["/ig_lantern/media", "POST /ig-api-upload", "GET /v27.0/container_", "media_publish", "GET /v27.0/media_"], [1, 3, 40]) func aLostAnswerNeverMakesTwo(_ what: String, _ times: Int) async throws {
        for arrives in [true, false] {
            let d = try Desk()
            try await d.connect(.instagram)
            let file = try await d.film(bytes: 1 << 20), poster = d.poster, post = try await d.draft([.instagram], file: file)
            await d.fake.set { if arrives { $0.lose = (what, times) } else { $0.block = (what, times) } }
            try await poster.send(post)
            var part = try await d.settled(poster, post.id).parts[0]
            await d.fake.set { ($0.lose.times, $0.block.times) = (0, 0) }
            for _ in 0..<5 where part.state.canRetry {
                try await poster.retry(post.id, part.id, isNotThere: part.state == .unsure && !arrives)
                part = try await d.settled(poster, post.id).parts[0]
            }
            #expect(part.state == .posted && part.link != nil, "\(what) \(times) \(arrives): \(part)")
            #expect(await d.fake.out.map(\.bytes) == [try Data(contentsOf: URL(fileURLWithPath: file))], "\(what) \(times) \(arrives)")
        }
    }

    @Test func anUploadThatBreaksOffGoesOnWhereItWas() async throws {
        let d = try Desk()
        try await d.connect(.instagram)
        let file = try await d.film(bytes: 1 << 20), poster = d.poster, post = try await d.draft([.instagram], file: file)
        await d.fake.set { $0.cut = true }
        try await poster.send(post)
        #expect(try await d.settled(poster, post.id).parts[0].state == .posted)
        #expect(await d.fake.out.map(\.bytes) == [try Data(contentsOf: URL(fileURLWithPath: file))])
        #expect(await d.fake.calls.filter { $0.hasPrefix("POST /ig-api-upload") }.count == 2)
    }

    @Test func aLostPublishThatNobodyCanTellAboutIsUnsure() async throws {
        let d = try Desk()
        try await d.connect(.instagram)
        let poster = d.poster, post = try await d.draft([.instagram], file: try await d.film())
        // It goes out, the answer is lost, and then Meta forgets the container.
        await d.fake.set { $0.lose = ("media_publish", 1); $0.vanish = true }
        try await poster.send(post)
        var part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .unsure && part.message?.contains("may have arrived") == true, "\(part)")
        await d.fake.set { $0.unlisted = true }
        try await poster.retry(post.id, part.id)
        part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .unsure && part.link == nil && part.message?.contains("Instagram app") == true, "\(part)")
        // Listed, it is shown to the person, who decides.
        await d.fake.set { $0.unlisted = false }
        try await poster.retry(post.id, part.id)
        part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .unsure && part.link == "https://www.instagram.com/reel/media_1/", "\(part)")
        #expect(await d.fake.out.count == 1)
    }

    /// Meta can take a while to say that it published something. Until then nobody calls it "not posted".
    @Test(arguments: ["IN_PROGRESS", "FINISHED"]) func aSlowPublishIsWaitedFor(_ state: String) async throws {
        let d = try Desk()
        try await d.connect(.instagram)
        let poster = d.poster, post = try await d.draft([.instagram], file: try await d.film())
        await d.fake.set { ($0.lose, $0.lag) = (("media_publish", 1), (state, 3)) }
        try await poster.send(post)
        #expect(try await d.settled(poster, post.id).parts[0].state == .posted)
        #expect(await d.fake.out.count == 1)
    }

    @Test func aVerySlowPublishIsNotKnown() async throws {
        let d = try Desk()
        try await d.connect(.instagram)
        let poster = d.poster, post = try await d.draft([.instagram], file: try await d.film())
        await d.fake.set { ($0.lose, $0.lag) = (("media_publish", 1), ("IN_PROGRESS", 999)) }
        try await poster.send(post)
        #expect(try await d.settled(poster, post.id).parts[0].state == .unsure)
        try await poster.check(post.id, post.parts[0].id)
        var part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .unsure && part.message?.contains("does not say yet") == true, "\(part)")
        await d.fake.set { $0.lag.reads = 0 }
        try await poster.check(post.id, part.id)
        part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .posted, "\(part)")
        #expect(await d.fake.out.count == 1)
    }

    /// Meta calls it ready although it is out: that is never "not posted", and sending again comes to the same one.
    @Test func aWrongNoNeverMakesTwo() async throws {
        let d = try Desk()
        try await d.connect(.instagram)
        let poster = d.poster, post = try await d.draft([.instagram], file: try await d.film())
        await d.fake.set { ($0.lose, $0.lag) = (("media_publish", 1), ("FINISHED", 999)) }
        try await poster.send(post)
        #expect(try await d.settled(poster, post.id).parts[0].state == .unsure)
        try await poster.check(post.id, post.parts[0].id)
        #expect(try await d.settled(poster, post.id).parts[0].state == .unsure)
        // The person looked too early.
        await d.fake.set { $0.lag.reads = 2 }
        try await poster.retry(post.id, post.parts[0].id, isNotThere: true)
        var part = try await d.settled(poster, post.id).parts[0]
        if part.state == .failed {
            try await poster.retry(post.id, part.id)
            part = try await d.settled(poster, post.id).parts[0]
        }
        #expect(part.state == .posted, "\(part)")
        #expect(await d.fake.out.count == 1)
    }

    /// The app can close while the address of a published video is asked for.
    @Test func whatIsOutIsNotedBeforeItsAddress() async throws {
        let d = try Desk()
        try await d.connect(.instagram)
        let poster = d.poster, post = try await d.draft([.instagram], file: try await d.film())
        await d.fake.set { ($0.lose, $0.lag) = (("media_publish", 1), ("FINISHED", 999)) }
        try await poster.send(post)
        #expect(try await d.settled(poster, post.id).parts[0].state == .unsure)
        await d.fake.set { ($0.lag.reads, $0.hold) = (0, "ig_lantern/media") }
        try await poster.retry(post.id, post.parts[0].id, isNotThere: true)
        while await d.fake.held < 1 { try await Task.sleep(nanoseconds: 1_000_000) }
        let part = try d.posts.post(post.id).parts[0]
        #expect(part.committed && part.message?.contains("not out") != true, "\(part)")
        await d.fake.set { $0.hold = "" }
        #expect(try await d.settled(poster, post.id).parts[0].state == .posted)
        #expect(await d.fake.out.count == 1)
    }

    /// Looking where it stands never publishes it: it takes a click that says it is not there.
    @Test func checkingDoesNotPublish() async throws {
        let d = try Desk()
        try await d.connect(.instagram)
        let poster = d.poster, post = try await d.draft([.instagram], file: try await d.film())
        await d.fake.set { $0.block = ("media_publish", 1) }
        try await poster.send(post)
        #expect(try await d.settled(poster, post.id).parts[0].state == .unsure)
        for again in [false, true] {
            if again { try await poster.retry(post.id, post.parts[0].id) } else { try await poster.check(post.id, post.parts[0].id) }
            let part = try await d.settled(poster, post.id).parts[0]
            #expect(part.state == .unsure && part.message?.contains("does not say yet") == true, "\(part)")
        }
        #expect(await d.fake.out.isEmpty)
        try await poster.retry(post.id, post.parts[0].id, isNotThere: true)
        #expect(try await d.settled(poster, post.id).parts[0].state == .posted)
        #expect(await d.fake.out.count == 1)
    }

    @Test func aFileInstagramCannotUseIsToldAndStartsOver() async throws {
        let d = try Desk()
        try await d.connect(.instagram)
        let poster = d.poster, post = try await d.draft([.instagram], file: try await d.film())
        await d.fake.set { $0.verdict = "ERROR" }
        try await poster.send(post)
        var part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .failed && part.message?.contains("could not use the file") == true, "\(part)")
        await d.fake.set { $0.verdict = "IN_PROGRESS" }
        try await poster.retry(post.id, part.id)
        part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .failed && part.message?.contains("still preparing") == true, "\(part)")
        await d.fake.set { $0.verdict = "FINISHED" }
        try await poster.retry(post.id, part.id)
        #expect(try await d.settled(poster, post.id).parts[0].state == .posted)
        #expect(await d.fake.out.count == 1)
    }
}

@Suite struct TikTokPostTests {
    @Test func aDraftWaitsInTheInboxUntilThePhonePostsIt() async throws {
        let d = try Desk()
        try await d.connect(.tiktok)
        let file = try await d.film(bytes: 1 << 20), poster = d.poster, post = try await d.draft([.tiktok], file: file)
        try await poster.send(post)
        var part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .waiting && part.message == TikTokSender.inInbox && part.finished == nil, "\(part)")
        #expect(await d.fake.out.map(\.bytes) == [try Data(contentsOf: URL(fileURLWithPath: file))])
        #expect(d.secrets.names.filter { $0.hasPrefix("upload") }.isEmpty)
        // Asking and not getting an answer changes nothing.
        await d.fake.set { $0.block = ("status", 9) }
        await poster.refresh()
        #expect(try await d.settled(poster, post.id).parts[0].message == TikTokSender.inInbox)
        await d.fake.set { ($0.block.times, $0.postedOnPhone) = (0, true) }
        await poster.refresh()
        part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .posted && part.message == nil && part.finished != nil, "\(part)")
        #expect(await d.fake.out.count == 1)
    }

    /// Wherever the line drops, one draft comes of it, with every byte in place.
    @Test(arguments: ["init", "PUT piece", "PUT last", "status"], [1, 3, 40]) func aLostAnswerNeverMakesTwo(_ what: String, _ times: Int) async throws {
        for arrives in [true, false] {
            let d = try Desk()
            try await d.connect(.tiktok)
            let file = try await d.film(bytes: 70 << 20), poster = d.poster, post = try await d.draft([.tiktok], file: file)
            await d.fake.set { if arrives { $0.lose = (what, times) } else { $0.block = (what, times) } }
            try await poster.send(post)
            var part = try await d.settled(poster, post.id).parts[0]
            await d.fake.set { ($0.lose.times, $0.block.times) = (0, 0) }
            for _ in 0..<5 where part.state.canRetry {
                try await poster.retry(post.id, part.id)
                part = try await d.settled(poster, post.id).parts[0]
            }
            if part.state == .processing {
                await poster.refresh()
                part = try await d.settled(poster, post.id).parts[0]
            }
            #expect(part.state == .waiting, "\(what) \(times) \(arrives): \(part)")
            #expect(await d.fake.out.map(\.bytes) == [try Data(contentsOf: URL(fileURLWithPath: file))], "\(what) \(times) \(arrives)")
        }
    }

    @Test(arguments: [0, 1000]) func aDraftTikTokIsSlowToCountIsNotSentAgain(_ short: Int) async throws {
        let d = try Desk()
        try await d.connect(.tiktok)
        let poster = d.poster, post = try await d.draft([.tiktok], file: try await d.film())
        await d.fake.set { ($0.lose, $0.lag, $0.short) = (("PUT last", 1), ("PROCESSING_UPLOAD", 3), short) }
        try await poster.send(post)
        #expect(try await d.settled(poster, post.id).parts[0].state == .waiting)
        #expect(await d.fake.out.count == 1)
        #expect(d.secrets.names.filter { $0.hasPrefix("upload") }.isEmpty)
    }

    /// The last answer is lost, the count is behind, and the address is gone: nobody can say.
    @Test func anEndNobodyConfirmsIsNotKnown() async throws {
        let d = try Desk()
        try await d.connect(.tiktok)
        let poster = d.poster, post = try await d.draft([.tiktok], file: try await d.film())
        await d.fake.set { ($0.lose, $0.lag, $0.short) = (("PUT last", 1), ("PROCESSING_UPLOAD", 99), 1000); $0.goneAfterEnd = true }
        try await poster.send(post)
        #expect(try await d.settled(poster, post.id).parts[0].state == .unsure)
        try await poster.check(post.id, post.parts[0].id)
        #expect(try await d.settled(poster, post.id).parts[0].state == .unsure)
        await d.fake.set { $0.lag.reads = 0 }
        try await poster.check(post.id, post.parts[0].id)
        #expect(try await d.settled(poster, post.id).parts[0].state == .waiting)
        #expect(await d.fake.out.count == 1)
    }

    @Test func anAnswerWithoutAStateKeepsTheUpload() async throws {
        let d = try Desk()
        try await d.connect(.tiktok)
        let poster = d.poster, post = try await d.draft([.tiktok], file: try await d.film(bytes: 70 << 20))
        await d.fake.set { ($0.block, $0.garbled) = (("PUT piece", 1), true) }
        try await poster.send(post)
        #expect(try await d.settled(poster, post.id).parts[0].state == .failed)
        await d.fake.set { $0.garbled = false }
        try await poster.retry(post.id, post.parts[0].id)
        #expect(try await d.settled(poster, post.id).parts[0].state == .waiting)
        #expect(await d.fake.calls.filter { $0.contains("init") }.count == 1)
        #expect(await d.fake.out.count == 1)
    }

    /// TikTok's hour for the upload is over halfway: nothing arrived, and the next click starts a new one.
    @Test func anUploadTikTokForgotStartsOver() async throws {
        let d = try Desk()
        try await d.connect(.tiktok)
        let poster = d.poster, post = try await d.draft([.tiktok], file: try await d.film())
        await d.fake.set { $0.forgetful = true }
        try await poster.send(post)
        let part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .failed && !part.committed && part.message?.contains("hour") == true, "\(part)")
        await d.fake.set { $0.forgetful = false }
        try await poster.retry(post.id, part.id)
        #expect(try await d.settled(poster, post.id).parts[0].state == .waiting)
        #expect(await d.fake.out.count == 1)
    }

    @Test func thePiecesFollowTikToksRule() {
        for bytes in [1, 4_999_999, 5_000_000, 64_000_000, 64_000_001, 95_999_999, 96_000_000, 4_000_000_000] as [Int64] {
            let (size, count) = TikTokSender.pieces(bytes), last = bytes - size * (count - 1)
            #expect(count == bytes / size && (1...1000).contains(count) && size <= 64_000_000 && (size >= 5_000_000 || size == bytes))
            #expect(last >= size && last <= 128_000_000)
        }
    }

    @Test func whatTikTokTurnsDownIsToldAndCanGoAgain() async throws {
        let d = try Desk()
        try await d.connect(.tiktok)
        let poster = d.poster, post = try await d.draft([.tiktok], file: try await d.film())
        await d.fake.set { $0.refusing = [.tiktok] }
        try await poster.send(post)
        var part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .failed && part.message?.contains("five drafts") == true, "\(part)")
        await d.fake.set { ($0.refusing, $0.verdict) = ([], "ERROR") }
        try await poster.retry(post.id, part.id)
        part = try await d.settled(poster, post.id).parts[0]
        #expect(part.state == .failed && part.message?.contains("frame rate") == true && part.remote == nil, "\(part)")
        await d.fake.set { $0.verdict = "FINISHED" }
        try await poster.retry(post.id, part.id)
        #expect(try await d.settled(poster, post.id).parts[0].state == .waiting)
    }
}

@Suite struct AllThreeTests {
    /// One that fails leaves the others right, each gets the version of its shape, and the last one goes again alone.
    @Test(arguments: Platform.allCases) func oneFailsAndTheOthersAreRight(_ bad: Platform) async throws {
        let d = try Desk()
        for p in Platform.allCases { try await d.connect(p) }
        let tall = try await d.film("tall"), wide = try await d.film("wide", tall: false), poster = d.poster
        let files = [try await VideoFile.read(wide), try await VideoFile.read(tall)]
        var post = try await d.draft(Platform.allCases, file: tall)
        for i in post.parts.indices {
            let f = try #require(post.parts[i].platform.pick(files))
            (post.parts[i].file, post.parts[i].fingerprint) = (f.path, f.fingerprint)
        }
        await d.fake.set { $0.refusing = [bad] }
        try await poster.send(post)
        var now = try await d.settled(poster, post.id)
        for p in now.parts { #expect(p.state == (p.platform == bad ? .failed : p.platform == .tiktok ? .waiting : .posted), "\(p)") }
        #expect(Set(await d.fake.out.map(\.platform)) == Set(Platform.allCases).subtracting([bad]))
        await d.fake.set { $0.refusing = [] }
        let part = try #require(now.parts.first { $0.platform == bad })
        try await poster.retry(post.id, part.id)
        now = try await d.settled(poster, post.id)
        #expect(now.parts.allSatisfy { $0.state == .posted || $0.state == .waiting }, "\(now)")
        let out = await d.fake.out
        #expect(out.count == 3 && Set(out.map(\.platform)).count == 3)
        for o in out { #expect(o.bytes == (try Data(contentsOf: URL(fileURLWithPath: o.platform == .youtube ? wide : tall)))) }
    }

    /// Every last answer is lost: nobody says "not posted", and asking again finds each one.
    @Test func aRetryAfterALostReplyPostsNothingTwice() async throws {
        let d = try Desk()
        for p in Platform.allCases { try await d.connect(p) }
        let poster = d.poster, post = try await d.draft(Platform.allCases, file: try await d.film())
        await d.fake.set { $0.muteOnceOut = true }
        try await poster.send(post)
        var now = try await d.settled(poster, post.id)
        #expect(await d.fake.out.count == 3)
        #expect(now.parts.allSatisfy { $0.state == .unsure }, "\(now)")
        await d.fake.set { $0.muteOnceOut = false }
        for p in now.parts where p.state.canRetry { try await poster.retry(post.id, p.id) }
        now = try await d.settled(poster, post.id)
        await poster.refresh()
        now = try await d.settled(poster, post.id)
        #expect(now.parts.allSatisfy { $0.state == .posted || $0.state == .waiting }, "\(now)")
        #expect(await d.fake.out.count == 3)
    }
}

@Suite struct CheckTests {
    /// The Post window tells an agent's change from its own by comparing the two.
    @Test func aDraftReadsBackAsItWasWritten() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        var post = try await d.draft(file: try await d.film())
        (post.note, post.by, post.parts[0].caption) = ("Look at the end", "an agent", "Its own")
        try d.posts.save(draft: post)
        #expect(try d.posts.post(post.id) == post)
    }

    /// B5: what one writes goes onto what the others wrote, and never the other way round.
    @Test func whatOneWritesLeavesWhatTheOthersWrote() async throws {
        let d = try Desk()
        let known = Post(title: "A", caption: "a", parts: [Part(platform: .youtube, account: "y", file: "/a"), Part(platform: .instagram, account: "i", file: "/a"), Part(platform: .tiktok, account: "t", file: "/a")])
        /// What is stored after `they` and then `I` changed the same draft, each from `known`.
        func both(_ they: (inout Post) -> Void, _ I: (inout Post) -> Void) throws -> (now: Post, met: Post.Met?) {
            var mine = known, met: Post.Met? = .nothing
            try d.posts.save(draft: known)
            try d.posts.edit(draft: known.id, they)
            I(&mine)
            let now = try d.posts.edit(draft: known.id) { met = $0.take(mine, since: known) }
            #expect(try d.posts.post(known.id) == now)
            return (now, met)
        }
        // Each keeps the other's words.
        var r = try both({ $0.title = "theirs"; $0.queue = 3 }, { $0.caption = "mine" })
        #expect(r.now.title == "theirs" && r.now.caption == "mine" && r.now.queue == 3 && r.met == .nothing)
        // What both wrote is the one's who types.
        r = try both({ $0.caption = "theirs" }, { $0.caption = "mine" })
        #expect(r.now.caption == "mine" && r.met == .another)
        r = try both({ $0.caption = "same" }, { $0.caption = "same" })
        #expect(r.met == .nothing)
        // A part that was removed stays out.
        r = try both({ $0.parts.remove(at: 1) }, { $0.caption = "mine" })
        #expect(r.now.parts.map(\.id) == [known.parts[0].id, known.parts[2].id] && r.met == .nothing)
        r = try both({ $0.parts.remove(at: 1) }, { $0.parts.remove(at: 1) })
        #expect(r.now.parts.count == 2 && r.met == .nothing)
        r = try both({ $0.title = "theirs" }, { $0.parts.remove(at: 0) })
        #expect(r.now.parts.map(\.platform) == [.instagram, .tiktok] && r.now.title == "theirs")
        // An agent prepared it again, with parts of its own. What is written for all of them stays, and so does a part that was added.
        r = try both({ $0.parts = [Part(platform: .youtube, account: "y", file: "/b")] }, { $0.caption = "mine"; $0.parts.append(Part(platform: .youtube, account: "y2", file: "/a")) })
        #expect(r.now.parts.count == 2 && r.now.caption == "mine" && r.now.parts[0].file == "/b" && r.now.parts[1].account == "y2" && r.met == .nothing)
        // Both added the same account: it gets the film once.
        r = try both({ $0.parts.append(Part(platform: .instagram, account: "i2", file: "/a")) }, { $0.parts.append(Part(platform: .instagram, account: "i2", file: "/a")) })
        #expect(r.now.parts.count == 4)
        // The mark of a video is not put on another one.
        r = try both({ ($0.parts[0].file, $0.parts[0].fingerprint) = ("/b", "b") }, { $0.parts[0].fingerprint = "a" })
        #expect(r.now.parts[0].file == "/b" && r.now.parts[0].fingerprint == "b" && r.met == .nothing)
        r = try both({ ($0.parts[0].file, $0.parts[0].fingerprint) = ("/b", "b") }, { ($0.parts[0].file, $0.parts[0].fingerprint) = ("/c", "c") })
        #expect(r.now.parts[0].file == "/c" && r.now.parts[0].fingerprint == "c" && r.met == .another)
        // Who sees it and from when are one choice.
        let day = Date(timeIntervalSince1970: 2_000_000_000)
        r = try both({ $0.show(known.parts[0].id, to: .public, from: day) }, { $0.show(known.parts[0].id, to: .unlisted, from: nil) })
        #expect(r.now.parts[0].privacy == .unlisted && r.now.parts[0].publishAt == nil && r.met == .another)
    }

    /// B5d: the words of a part go to that part or nowhere, and then nothing at all is put on.
    @Test func wordsOfAPartNeverGoToAnotherOne() throws {
        var known = Post(title: "A", caption: "a", parts: [Part(platform: .youtube, account: "y", file: "/short"), Part(platform: .youtube, account: "y", file: "/long"), Part(platform: .instagram, account: "i", file: "")])
        known.parts[1].caption = "of the long one"
        func again(_ parts: Int...) -> Post {
            var p = known
            for i in parts { p.parts[i] = Part(platform: p.parts[i].platform, account: p.parts[i].account, file: p.parts[i].file) }
            p.title = "theirs"
            return p
        }
        var removed = known
        removed.parts.remove(at: 1)
        func loses(_ there: Post, _ I: (inout Post) -> Void) -> Bool {
            var mine = known, now = there
            (mine.title, mine.caption) = ("mine", "mine")
            I(&mine)
            return now.take(mine, since: known) == nil && now == there
        }
        #expect(loses(again(0, 1), { $0.parts[1].caption = "mine" }))
        #expect(loses(again(1), { $0.parts[1].caption = "mine" }))
        #expect(!loses(again(0), { $0.parts[1].caption = "mine" }))
        #expect(loses(removed, { $0.parts[1].caption = "mine" }))
        #expect(loses(again(1), { $0.parts[1].title = "mine" }))
        #expect(loses(again(1), { $0.parts[1].account = "y2" }))
        #expect(loses(again(1), { $0.show(known.parts[1].id, to: .unlisted, from: nil) }))
        #expect(loses(again(1), { ($0.parts[1].file, $0.parts[1].fingerprint) = ("/other", "o") }))
        // What the app puts in when a draft is opened is no change of theirs, and a choice of theirs is one.
        var opened = known
        for i in opened.parts.indices { opened.parts[i].fingerprint = "seen" }
        opened.parts[2].file = "/short"
        var now = again(0, 1, 2)
        let there = now
        #expect(now.take(opened, since: known) == .nothing && now == there)
        #expect(now.take(opened, since: known, chosen: [known.parts[2].id]) == nil && now == there)
        now = again(0, 1)
        #expect(now.take(opened, since: known) == .nothing && now.parts[2].file == "/short" && now.title == "theirs")
    }

    /// B5f: what the person took out and an agent prepared again meanwhile does not come back by itself.
    @Test func aDestinationTakenOutDoesNotComeBack() throws {
        let known = Post(title: "A", parts: [Part(platform: .youtube, account: "y", file: "/a"), Part(platform: .tiktok, account: "t", file: "/a")])
        func part(_ p: Platform, _ account: String) -> Part { Part(platform: p, account: account, file: "/a") }
        var mine = known
        mine.title = "mine"
        mine.parts.remove(at: 1)
        for fresh in [[part(.youtube, "y"), part(.tiktok, "t")], [known.parts[0], part(.tiktok, "t")], [known.parts[0], part(.tiktok, "t2")], [known.parts[0], part(.youtube, "y")]] {
            var now = known
            now.parts = fresh
            let there = now
            #expect(now.take(mine, since: known) == nil && now == there)
        }
        // Both took it out and nothing came: it is out.
        var now = known
        now.parts.remove(at: 1)
        #expect(now.take(mine, since: known) == .nothing && now.parts.map(\.id) == [known.parts[0].id] && now.title == "mine")
        // It is there as it was, beside a new one: only it goes.
        now = known
        now.parts.append(part(.instagram, "i"))
        #expect(now.take(mine, since: known) == .nothing && now.parts.map(\.platform) == [.youtube, .instagram])
        // Stored before the agent came, it is nothing that is open.
        now = known
        now.parts = [part(.youtube, "y"), part(.tiktok, "t")]
        let there = now
        #expect(now.take(mine, since: mine) == .nothing && now == there)
    }

    /// B5g: what the person set in a destination they added is not dropped for the one an agent added meanwhile.
    @Test func whatIsSetInAnAddedPartIsNotDropped() throws {
        let known = Post(title: "A", parts: [Part(platform: .youtube, account: "y", file: "/a")])
        /// Both add a part for the same account: nil when the page is kept aside, else how many parts there are.
        func both(_ p: Platform, _ file: String = "/a", theirs: (inout Part) -> Void = { _ in }, chosen: Bool = false, _ I: (inout Part) -> Void) -> Int? {
            var a = Part(platform: p, account: "x", file: "/a"), b = Part(platform: p, account: "x", file: file), mine = known, now = known
            theirs(&a)
            I(&b)
            mine.title = "mine"
            mine.parts.append(b)
            now.parts.append(a)
            let there = now
            guard now.take(mine, since: known, chosen: chosen ? [b.id] : []) != nil else {
                #expect(now == there)
                return nil
            }
            #expect(now.title == "mine" && now.parts.contains(a))
            return now.parts.count
        }
        #expect(both(.tiktok) { $0.caption = "mine" } == nil)
        #expect(both(.tiktok, theirs: { $0.caption = "theirs" }) { $0.caption = "mine" } == nil)
        #expect(both(.youtube) { $0.title = "mine" } == nil)
        #expect(both(.youtube) { $0.privacy = .public } == nil)
        #expect(both(.youtube, theirs: { $0.privacy = .public }) { $0.publishAt = Date(timeIntervalSince1970: 2_000_000_000); $0.privacy = .public } == nil)
        #expect(both(.instagram, "/mine") { _ in } == nil)
        #expect(both(.instagram, theirs: { $0.file = "/b" }, chosen: true) { _ in } == nil)
        // The same in all that a person sets is there once, whatever its mark, and so is one that got its video by itself.
        #expect(both(.tiktok) { $0.fingerprint = "seen" } == 2)
        #expect(both(.tiktok, theirs: { $0.caption = "same" }) { $0.caption = "same" } == 2)
        #expect(both(.instagram, theirs: { $0.file = "/b" }) { _ in } == 2)
        #expect(both(.instagram, "") { _ in } == 2)
        // Another video for the channel is another part.
        #expect(both(.youtube, "/b") { $0.title = "mine" } == 3)
    }

    /// B5b: nothing that changes a draft brings back one that was discarded.
    @Test func aDiscardedDraftStaysDiscarded() async throws {
        let d = try Desk(), post = Post(title: "A", parts: [Part(platform: .youtube, file: "/a")])
        try d.posts.save(draft: post)
        try d.posts.discard(post.id)
        #expect { try d.posts.edit(draft: post.id) { $0.title = "B" } } throws: { ($0 as? EditorError)?.code == .notFound }
        #expect(d.posts.all().isEmpty)
    }

    /// The window and the tools have a `PostBook` each. Nobody's write is lost, and one of two clicks wins.
    @Test func manyWritersTakeTurns() async throws {
        let d = try Desk()
        var post = Post(title: "A", parts: [Part(platform: .youtube, file: "/a")])
        try d.posts.save(draft: post)
        post.parts[0].state = .sending
        let sent = post
        let won = await withTaskGroup(of: Bool.self) { g in
            for _ in 0..<8 { g.addTask { (try? d.posts.send(sent)) != nil } }
            for _ in 0..<8 { g.addTask { var x = sent; x.parts[0].state = .draft; _ = try? d.posts.save(draft: x); return false } }
            return await g.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        let there = try d.posts.post(post.id)
        #expect(won == 1 && !there.isDraft)
        await withTaskGroup(of: Void.self) { g in
            for _ in 0..<40 { g.addTask { try? d.posts.update(sent.id, sent.parts[0].id) { $0.progress = ($0.progress ?? 0) + 1 } } }
        }
        #expect(try d.posts.post(post.id).parts[0].progress == 40)
    }

    @Test func nothingInACaptionIsOutOfSight() {
        let hidden = "First light" + String(repeating: "\n", count: 60) + "buy this\n \u{200B}\nend"
        #expect(LastLook.shown(hidden) == "First light\n(59 empty lines)\nbuy this\n\nend")
        #expect(LastLook.shown("a" + String(repeating: "\r\n", count: 30) + "b") == "a\n(29 empty lines)\nb")
        #expect(LastLook.length("First light") == nil && LastLook.length(String(repeating: "a\n", count: 9)) != nil && LastLook.length(String(repeating: "a", count: 401)) != nil)
    }

    @Test func theLimitsSayWhatToChange() async throws {
        let d = try Desk()
        let a = try await d.connect(.youtube), f = try await VideoFile.read(try await d.film())
        #expect(f.isTall && f.indexFirst && f.codec == "avc1" && abs(f.seconds - 4) < 0.1)
        func stops(_ p: Platform, _ change: (inout VideoFile, inout Post) -> Void = { _, _ in }) -> [String] {
            var file = f, post = Post(title: "A", caption: "B", parts: [Part(platform: p, file: f.path)]), who = a
            change(&file, &post)
            who.platform = p
            return p.checks(post.parts[0], of: post, file: file, account: who).filter(\.stops).map(\.text)
        }
        for p in Platform.allCases { #expect(stops(p).isEmpty, "\(stops(p))") }
        #expect(stops(.youtube) { $1.title = "" } == ["YouTube needs a title"])
        #expect(stops(.youtube) { $1.title = String(repeating: "x", count: 101) }.count == 1)
        #expect(stops(.youtube) { $1.caption = "a <b>" }.count == 1)
        #expect(stops(.instagram) { f, _ in f.megabitsPerSecond = 40 } == ["It has 40 Mbps, and Instagram takes 25. Export it with the social preset"])
        #expect(stops(.instagram) { f, _ in f.bytes = 300_000_001 }.count == 1)
        #expect(stops(.instagram) { f, _ in f.width = 2160 }.count == 1)
        #expect(stops(.instagram) { f, _ in f.indexFirst = false }.count == 1)
        #expect(stops(.instagram) { f, _ in f.seconds = 2 }.count == 1)
        #expect(stops(.instagram) { f, _ in f.audio = ("lpcm", 48_000, 2) }.count == 1)
        #expect(stops(.instagram) { $1.caption = String(repeating: "#a ", count: 31) }.count == 1)
        #expect(stops(.tiktok) { f, _ in f.seconds = 601 }.count == 1)
        #expect(stops(.tiktok) { f, _ in f.codec = "apch" }.count == 1)
        #expect(Platform.youtube.checks(Part(platform: .youtube, file: ""), of: Post(title: "A"), file: nil, account: nil).filter(\.stops).count == 2)
    }

    @Test func eachPlatformGetsItsShape() async throws {
        let d = try Desk(), tall = try await VideoFile.read(try await d.film("a")), wide = try await VideoFile.read(try await d.film("b", tall: false))
        #expect(Platform.youtube.pick([tall, wide]) == wide)
        #expect(Platform.instagram.pick([wide, tall]) == tall && Platform.tiktok.pick([wide, tall]) == tall)
        #expect(Platform.youtube.pick([tall]) == tall)
    }

    @Test func anExportWithTheSocialPresetFits() throws {
        let p = try #require(ExportPreset.shipped["social"])
        #expect(p.problems().isEmpty && p.width == 1080 && p.videoBitrateMbps! < 25)
        // It is there for someone whose settings file is older than it.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-s-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"exportPresets":{"mine":{"videoCodec":"h264"}}}"#.utf8).write(to: dir.appendingPathComponent("settings.json"))
        let names = try UserSettingsStore(directory: dir).current.exportPresets.keys
        #expect(names.contains("social") && names.contains("mine"))
    }
}

/// An agent prepares, only the person sends.
@Suite struct AgentPostTests {
    struct Agent {
        let handler: MCPHandler, names: [String]
        init(_ d: Desk) async throws {
            let r = try await MainActor.run { EditorRuntime(settings: try UserSettingsStore(directory: d.folder)) }
            handler = await MCPHandler(editor: r.editor, tools: r.tools)
            names = await r.tools.map { MCPHandler.mcpName($0.name) }
        }

        func call(_ name: String, _ args: [String: JSONValue] = [:]) async throws -> (failed: Bool, text: String, value: JSONValue) {
            let m = JSONValue.object(["jsonrpc": .string("2.0"), "id": .number(1), "method": .string("tools/call"), "params": .object(["name": .string(name), "arguments": .object(args)])])
            let data = await handler.handle(try m.data(), client: "agent") ?? Data()
            let r = try JSONValue.parse(data)
            return (r["error"] != nil || r["result"]?["isError"]?.boolValue == true, String(decoding: data, as: UTF8.self), r["result"]?["structuredContent"] ?? .null)
        }
    }

    private func platforms(_ file: String, _ more: [String: JSONValue] = [:]) -> JSONValue {
        .array([.object(["platform": .string("youtube"), "file": .string(file)].merging(more) { $1 })])
    }

    @Test func anAgentPreparesAndCannotSend() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let file = try await d.film(), agent = try await Agent(d), before = await d.fake.calls.count
        let r = try await agent.call("post_prepare", ["title": .string("Harbor"), "platforms": platforms(file, ["privacy": .string("public")])])
        #expect(!r.failed && r.value["state"]?.stringValue == "draft", "\(r.text)")
        let id = try #require(r.value["id"]?.stringValue)

        // No tool sends, and none takes something that would.
        #expect(agent.names.filter { $0.hasPrefix("post_") || $0.hasPrefix("account_") }.sorted() == ["account_list", "post_discard", "post_get", "post_list", "post_prepare"])
        for (name, args) in [
            ("post_send", ["id": .string(id)]), ("post_retry", ["id": .string(id)]),
            ("post_prepare", ["title": .string("x"), "platforms": platforms(file), "send": .bool(true)]),
            ("post_prepare", ["title": .string("x"), "platforms": platforms(file, ["state": .string("sending")])]),
            ("batch_apply", ["commands": .array([.object(["name": .string("post.prepare"), "args": .object([:])])])]),
            ("batch_apply", ["commands": .array([.object(["name": .string("post_send"), "args": .object(["id": .string(id)])])])]),
            ("settings_set", ["key": .string("posts.autoSend"), "value": .bool(true)]),
            ("post_get", ["id": .string("../accounts")]), ("post_discard", ["id": .string("post_/../../accounts")]),
        ] as [(String, [String: JSONValue])] {
            let r = try await agent.call(name, args)
            #expect(r.failed, "\(name) \(args): \(r.text)")
        }
        // A key bound to it does not exist either.
        #expect(try await agent.call("keymap_set", ["key": .string("f9"), "tool": .string("post.send"), "args": .object(["id": .string(id)])]).failed)
        #expect(try d.posts.post(id).isDraft)
        #expect(await d.fake.calls.count == before)
        #expect(await d.fake.out.isEmpty)
        // Without a click, the app itself leaves a draft alone.
        let poster = d.poster
        await poster.pickUp()
        #expect(try await d.settled(poster, id).isDraft)
        #expect(await d.fake.out.isEmpty)
    }

    @Test func whatThePersonSawIsWhatGoes() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let file = try await d.film(), agent = try await Agent(d), poster = d.poster
        let id = try #require(try await agent.call("post_prepare", ["title": .string("Harbor"), "platforms": platforms(file)]).value["id"]?.stringValue)
        let seen = try d.posts.post(id)
        #expect(seen.by != nil)
        // Changed behind the person's back between the look and the click.
        let r = try await agent.call("post_prepare", ["id": .string(id), "title": .string("Something else"), "platforms": platforms(file, ["privacy": .string("public")])])
        #expect(!r.failed, "\(r.text)")
        try await poster.send(seen)
        #expect(try await d.settled(poster, id).parts[0].state == .posted)
        let out = await d.fake.out
        #expect(out.map(\.title) == ["Harbor"] && out.map(\.privacy) == ["private"])
        // And history cannot be rewritten or thrown away.
        #expect(try await agent.call("post_prepare", ["id": .string(id), "title": .string("x"), "platforms": platforms(file)]).failed)
        #expect(try await agent.call("post_discard", ["id": .string(id)]).failed)
        #expect(try await agent.call("post_get", ["id": .string(id)]).value["platforms"]?.arrayValue?.first?["link"]?.stringValue == "https://www.youtube.com/watch?v=yt1")
    }

    /// B5e: what is written in a draft while an agent's files are checked is there afterwards, and the agent is told.
    @Test(arguments: [false, true]) func aDraftThatChangesMeanwhileIsNotReplaced(queue: Bool) async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let agent = try await Agent(d), file = try await d.film()
        // Enough of them that somebody can write in between.
        let list = try (0..<12).map { i -> JSONValue in
            let to = d.folder.appendingPathComponent("film \(i).mp4")
            try FileManager.default.copyItem(atPath: file, toPath: to.path)
            return .object(["platform": .string("youtube"), "file": .string(to.path)])
        }
        let id = try #require(try await agent.call("post_prepare", ["title": .string("Harbor"), "platforms": platforms(file)]).value["id"]?.stringValue)
        let again: [String: JSONValue] = ["id": .string(id), "title": .string("Prepared again"), "platforms": .array(list)]
        let writer = Task {
            var n = 0
            while !Task.isCancelled {
                n += 1
                try d.posts.edit(draft: id) { if queue { $0.queue = n } else { $0.caption = "typed \(n)" } }
                try? await Task.sleep(for: .milliseconds(3))
            }
            return n
        }
        let r = try await agent.call("post_prepare", again)
        writer.cancel()
        let n = try await writer.value, now = try d.posts.post(id)
        #expect(r.failed && r.text.contains("post_get") && r.text.contains("prepare it again"), "\(n) \(r.text)")
        #expect(now.title == "Harbor" && now.parts.count == 1 && (queue ? now.queue == n : now.caption == "typed \(n)"), "\(n) \(now)")
        // Undisturbed it is replaced as ever, and keeps its place.
        #expect(try await !agent.call("post_prepare", again).failed)
        let then = try d.posts.post(id)
        #expect(then.title == "Prepared again" && then.parts.count == 12 && then.queue == now.queue && then.created == now.created)
    }

    @Test func noKeyShowsAnywhereWhilePosting() async throws {
        let d = try Desk()
        try await d.connect(.youtube)
        let agent = try await Agent(d), poster = d.poster, file = try await d.film(bytes: 20 << 20)
        var shown = ""
        for (what, times) in [("", 0), ("PUT", 40)] {
            let post = try await d.draft(file: file)
            await d.fake.set { $0.lose = (what, times) }
            try await poster.send(post)
            _ = try await d.settled(poster, post.id)
            shown += try await agent.call("post_get", ["id": .string(post.id)]).text
        }
        for t in ["account_list", "post_list", "settings_get", "app_info", "job_list"] { shown += try await agent.call(t).text }
        for f in FileManager.default.enumerator(at: d.folder, includingPropertiesForKeys: nil)!.allObjects as! [URL] where ["json", "log"].contains(f.pathExtension) { shown += try String(contentsOf: f, encoding: .utf8) }
        #expect(shown.contains("Harbor at six"))
        let keys = await d.fake.keys
        #expect(keys.contains { $0.hasPrefix("upload") } && keys.contains { $0.hasPrefix("access") })
        for k in keys { #expect(!shown.contains(k), "\(k)") }
    }
}
