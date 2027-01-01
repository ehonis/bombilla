import EditorKit
import Foundation
import MCPServer
import MediaEngine
import Testing
@testable import Posting

/// Accounts at the fake platforms, with a settings folder of their own.
final class Desk: Sendable {
    let folder: URL, book: AccountBook, secrets = MemorySecrets(), fake = FakePlatforms(), accounts: Accounts

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-post-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        book = AccountBook(directory: folder)
        accounts = Accounts(book: book, secrets: secrets, fake: fake)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    @discardableResult func connect(_ p: Platform) async throws -> Account {
        if try book.app(p) == nil { try await accounts.setApp(p, id: "app-\(p.rawValue)", secret: "SECRET-of-\(p.rawValue)") }
        let all = try await accounts.connect(p, timeout: 10) { [fake] in await fake.browser($0) }
        return try #require(all.first)
    }

    /// Everything written to the settings folder, as text.
    func written() throws -> String {
        var all = ""
        for case let f as URL in try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)) {
            if let d = try? Data(contentsOf: f) { all += String(decoding: d, as: UTF8.self) }
        }
        return all
    }
}

@Suite struct AccountTests {
    @Test func aFailedTestLeavesNoFilmBehind() throws {
        var folder: URL?
        func fail() throws {
            let desk = try Desk()
            folder = desk.folder
            try Data([1]).write(to: desk.folder.appendingPathComponent("film.mp4"))
            throw CancellationError()
        }
        #expect(throws: CancellationError.self) { try fail() }
        let path = try #require(folder?.path)
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test(arguments: Platform.allCases) func signsInSeesWhoSignsOutAndBack(_ p: Platform) async throws {
        let d = try Desk(), a = try await d.connect(p)
        #expect(a.state == .connected && a.name.hasPrefix("Lantern Street"))
        // Another start of the app finds it again.
        let later = Accounts(book: AccountBook(directory: d.folder), secrets: d.secrets, fake: d.fake)
        #expect(try await later.tokens(a.id).access.isEmpty == false)
        // Signing in again renews the same account.
        #expect(try await d.connect(p).id == a.id)
        #expect(try d.book.accounts().count == 1)
        #expect(try await d.accounts.signOut(a.id) == nil)
        #expect(try d.book.accounts().isEmpty)
        #expect(d.secrets.names == ["app.\(p.rawValue)"])
        await #expect(throws: PostProblem.self) { try await d.accounts.tokens(a.id) }
        #expect(try await d.connect(p).state == .connected)
    }

    /// Facebook leaves such a Page out of the person's list, though it was ticked.
    @Test func aPageOfABusinessPortfolioIsFound() async throws {
        let d = try Desk()
        await d.fake.set { ($0.portfolio, $0.linked) = (true, ["lantern", "harbor"]) }
        _ = try await d.connect(.instagram)
        let all = try d.book.accounts()
        #expect(all.map(\.state) == [.connected, .connected] && Set(all.map(\.remote)) == ["ig_lantern", "ig_harbor"])
        #expect(try await d.accounts.tokens(all[0].id).access.hasPrefix("page"))
        await d.accounts.check()
        #expect(try d.book.accounts().map(\.state) == [.connected, .connected])
        let text = try d.written()
        for k in await d.fake.keys { #expect(!text.contains(k)) }
    }

    /// Facebook asks for Pages only the first time, so a sign-in without one is taken back.
    @Test func aSignInWithoutAPageIsAskedAgain() async throws {
        let d = try Desk(), back = "DELETE /\(InstagramSignIn.version)/me/permissions"
        await d.fake.set { $0.linked = [] }
        await #expect(throws: PostProblem.self) { try await d.connect(.instagram) }
        #expect(await d.fake.calls.filter { $0 == back }.count == 1)
        await d.fake.set { $0.linked = ["lantern"] }
        #expect(try await d.connect(.instagram).state == .connected)
        // One that works would end with it.
        await d.fake.set { $0.linked = [] }
        await #expect(throws: PostProblem.self) { try await d.connect(.instagram) }
        #expect(await d.fake.calls.filter { $0 == back }.count == 1)
        #expect(try d.book.accounts().map(\.state) == [.connected])
    }

    @Test(arguments: Platform.allCases) func aPermissionLeftOutIsNamed(_ p: Platform) async throws {
        let d = try Desk()
        await d.fake.set { $0.refuses = [p.scopes[1]] }
        let a = try await d.connect(p)
        #expect(a.state == .missingPermission)
        #expect(a.problem?.contains(p.scopes[1].split(separator: "/").last!) == true)
        await #expect(throws: PostProblem.self) { try await d.accounts.tokens(a.id) }
    }

    @Test(arguments: Platform.allCases) func anEndedSignInIsShown(_ p: Platform) async throws {
        let d = try Desk(), a = try await d.connect(p)
        try expire(d, a)
        await d.fake.set { $0.ended = true }
        await d.accounts.check()
        #expect(try d.book.account(a.id)?.state == .expired)
        await d.fake.set { $0.ended = false }
        #expect(try await d.connect(p).id == a.id)
        #expect(try d.book.account(a.id)?.state == .connected)
    }

    private func expire(_ d: Desk, _ a: Account) throws {
        var t = try #require(try d.secrets.value("account.\(a.id)", Tokens.self))
        t.expires = t.expires.map { _ in Date() }
        try d.secrets.set("account.\(a.id)", t)
    }

    @Test func uploadsAtOnceShareOneRenewal() async throws {
        let d = try Desk(), a = try await d.connect(.tiktok)
        try expire(d, a)
        let before = await d.fake.calls.count
        let all = try await withThrowingTaskGroup(of: String.self) { g in
            for _ in 0..<8 { g.addTask { try await d.accounts.tokens(a.id).access } }
            return try await g.reduce(into: Set()) { $0.insert($1) }
        }
        #expect(all.count == 1)
        #expect(await d.fake.calls.count == before + 1)
        // And the new refresh token was kept: the old one is worth nothing now.
        try expire(d, a)
        #expect(try await d.accounts.tokens(a.id).access != all.first)
    }

    @Test func signingInAgainWinsOverARenewalUnderWay() async throws {
        let d = try Desk(), a = try await d.connect(.youtube)
        try expire(d, a)
        await d.fake.set { ($0.hold, $0.ended) = ("renewal", true) }
        let late = Task { try? await d.accounts.tokens(a.id) }
        while await d.fake.held < 1 { try await Task.sleep(nanoseconds: 1_000_000) }
        try await d.connect(.youtube)
        let fresh = try d.secrets.value("account.\(a.id)", Tokens.self)
        await d.fake.set { $0.hold = "" }
        _ = await late.value
        #expect(try d.book.account(a.id)?.state == .connected)
        #expect(try d.secrets.value("account.\(a.id)", Tokens.self) == fresh)
        // And one that works does not put back the older keys either.
        try expire(d, a)
        await d.fake.set { ($0.hold, $0.ended) = ("renewal", false) }
        let second = Task { try await d.accounts.tokens(a.id) }
        while await d.fake.held < 2 { try await Task.sleep(nanoseconds: 1_000_000) }
        try await d.connect(.youtube)
        let newest = try d.secrets.value("account.\(a.id)", Tokens.self)
        await d.fake.set { $0.hold = "" }
        #expect(try await second.value == newest)
        #expect(try d.secrets.value("account.\(a.id)", Tokens.self) == newest)
    }

    @Test func signingOutEndsASignInUnderWay() async throws {
        let d = try Desk(), a = try await d.connect(.youtube)
        let again = Task { try await d.accounts.connect(.youtube, timeout: 10) { url in
            _ = try? await d.accounts.signOut(a.id)
            return await d.fake.browser(url)
        } }
        await #expect(throws: CancellationError.self) { try await again.value }
        #expect(try d.book.accounts().isEmpty)
    }

    @Test func anInstagramAccountOutlivesItsFacebookLogin() async throws {
        let d = try Desk(), a = try await d.connect(.instagram)
        await d.fake.set { $0.loginEnded = true }
        await d.accounts.check()
        #expect(try d.book.account(a.id)?.state == .connected)
        // The login cannot be ended any more, and that is said.
        #expect(try await d.accounts.signOut(a.id)?.contains("Signed out here") == true)
    }

    @Test func anUnlinkedInstagramAccountIsShown() async throws {
        let d = try Desk()
        await d.fake.set { $0.linked = ["lantern", "harbor"] }
        try await d.connect(.instagram)
        #expect(try d.book.accounts().count == 2)
        await d.fake.set { $0.linked = ["lantern"] }
        await d.accounts.check()
        #expect(try d.book.accounts().map(\.state) == [.connected, .expired])
    }

    @Test func eachFacebookLoginIsEndedWithItsLastAccount() async throws {
        let d = try Desk()
        await d.fake.set { $0.linked = ["lantern", "harbor"] }
        try await d.connect(.instagram)
        await d.fake.set { ($0.person, $0.linked) = ("fb_2", ["meadow"]) }
        try await d.connect(.instagram)
        func ended() async -> Int { await d.fake.calls.filter { $0.hasPrefix("DELETE") }.count }
        for (a, n) in zip(try d.book.accounts(), [0, 1, 2]) {
            try await d.accounts.signOut(a.id)
            #expect(await ended() == n)
        }
    }

    @Test func signingOutWithAnOldTokenStillEndsIt() async throws {
        let d = try Desk(), a = try await d.connect(.tiktok)
        try expire(d, a)
        #expect(try await d.accounts.signOut(a.id) == nil)
        try await d.connect(.tiktok)
        let b = try #require(try d.book.accounts().first)
        try expire(d, b)
        await d.fake.set { $0.ended = true }
        #expect(try await d.accounts.signOut(b.id)?.contains("Signed out here") == true)
    }

    @Test func anotherDeveloperAppWaitsForTheSignOut() async throws {
        let d = try Desk(), a = try await d.connect(.tiktok)
        await #expect(throws: PostProblem.self) { try await d.accounts.setApp(.tiktok, id: "other", secret: "x") }
        try await d.accounts.setApp(.tiktok, id: "app-tiktok", secret: "a new secret")
        try await d.accounts.signOut(a.id)
        try await d.accounts.setApp(.tiktok, id: "other", secret: "x")
        try await d.accounts.forgetApp(.tiktok)
        #expect(d.secrets.names.isEmpty)
    }

    @Test func aGoogleAccountWithoutAChannelIsTold() {
        let r = FakePlatforms.json(401, ["error": ["message": "Unauthorized", "errors": [["reason": "youtubeSignupRequired"]]]])
        #expect(YouTubeSignIn.problem(r).message.contains("no YouTube channel"))
    }

    @Test func onlyTheSignInWeStartedIsTaken() async throws {
        let l = try Loopback(state: "right"), port = try await l.start()
        func visit(_ path: String) async throws -> Int? {
            let (_, r) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)\(path)")!)
            return (r as? HTTPURLResponse)?.statusCode
        }
        #expect(try await visit("/callback/?code=evil&state=wrong") == 400)
        #expect(try await visit("/elsewhere?code=evil&state=right") == 404)
        async let answer = l.answer(timeout: 10)
        #expect(try await visit("/callback/?code=good&state=right") == 200)
        #expect(try await answer["code"] == "good")
        // It is closed after the one answer.
        await #expect(throws: (any Error).self) { try await visit("/callback/?code=again&state=right") }
    }

    @Test func whatAPlatformSaysLosesItsKeys() {
        for key in ["Bearer ab.cd-efgh", "1//0gAbCd_ef/ghIJ-k", "4/0AbCdEfGh/iJ", "access_token=abc", #""refresh_token":"xyz""#, "code=12/34", "OAuth EAAG12345678"] {
            let said = PostProblem(.refused, "no: \(key) is not valid").message
            #expect(said.contains("…") && said.hasSuffix("is not valid"), "\(said)")
            for piece in ["cd-efgh", "ghIJ", "0AbC", "abc", "xyz", "12/34", "EAAG"] { #expect(!said.contains(piece), "\(said)") }
        }
        #expect(PostProblem(.refused, "a title has at most 100 characters, 1/2 of them").message == "a title has at most 100 characters, 1/2 of them")
    }

    @Test func aBrowserThatDoesNotOpenIsTold() async throws {
        let d = try Desk()
        try await d.accounts.setApp(.youtube, id: "a", secret: "b")
        await #expect(throws: PostProblem.self) { try await d.accounts.connect(.youtube) { _ in false } }
    }

    @Test func aSignInThatIsGivenUpEnds() async throws {
        let d = try Desk()
        try await d.accounts.setApp(.youtube, id: "a", secret: "b")
        let t = Task { try await d.accounts.connect(.youtube) { _ in true } }
        try await Task.sleep(nanoseconds: 100_000_000)
        t.cancel()
        await #expect(throws: CancellationError.self) { try await t.value }
        await #expect(throws: PostProblem.self) { try await d.accounts.connect(.youtube, timeout: 0.1) { _ in true } }
    }

    @Test func noKeyReachesAFileOrATool() async throws {
        let d = try Desk()
        for p in Platform.allCases { try await d.connect(p) }
        await d.accounts.check()
        var shown = try d.written()
        let runtime = try await MainActor.run { EditorRuntime(settings: try UserSettingsStore(directory: d.folder)) }
        let h = await MCPHandler(editor: runtime.editor, tools: runtime.tools)
        for name in ["account_list", "settings_get", "app_info"] {
            let call = Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"\(name)\"}}".utf8)
            shown += String(decoding: await h.handle(call) ?? Data(), as: UTF8.self)
        }
        #expect(shown.contains("Lantern Street Films"))
        let keys = await d.fake.keys
        #expect(keys.count > 9)
        for k in keys { #expect(!shown.contains(k)) }
    }

    @Test func aPlatformsWordsAreCleaned() {
        let s = PostProblem(.refused, "Error for https://x.com/a?access_token=EAAB12&b=1 with refresh_token: \"1//0gAb\", ya29.a0AfB_byC1234567890abcdefghijklmnop and code=4/xyz: status code: 400").message
        for bad in ["EAAB12", "0gAb", "ya29", "4/xyz"] { #expect(!s.contains(bad)) }
        #expect(s.contains("status code: 400"))
    }

    @Test func aDamagedListIsNotThrownAway() throws {
        let d = try Desk()
        try Data("{ not json".utf8).write(to: d.book.url)
        #expect(throws: (any Error).self) { try d.book.accounts() }
        #expect(throws: (any Error).self) { try d.book.change { $0.apps["youtube"] = "x" } }
        #expect(try String(contentsOf: d.book.url, encoding: .utf8) == "{ not json")
    }

    @Test func theKeychainKeepsAndForgets() throws {
        let k = KeychainStore(home: URL(fileURLWithPath: "/bombilla-test-\(UUID().uuidString)"))
        defer { try? k.remove("a") }
        do { try k.write("a", Data("one".utf8)) } catch let e as PostProblem where e.kind == .keychain {
            // A locked keychain, as over ssh.
            return
        }
        try k.write("a", Data("two".utf8))
        #expect(try k.read("a") == Data("two".utf8))
        try k.remove("a")
        #expect(try k.read("a") == nil)
    }
}
