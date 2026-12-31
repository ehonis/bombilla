#if DEBUG
import Foundation

/// The three platforms, pretended, in memory: for tests, and for looking at
/// the app without an account. Not in a release build, so nothing can point
/// the installed app at a stand-in.
public actor FakePlatforms: Transport {
    /// Every key it knows of or gave out, to check that none shows up anywhere.
    public private(set) var keys: Set<String> = []
    /// Requests it got, as "METHOD path".
    public private(set) var calls: [String] = []
    /// Permissions the person leaves out at sign-in.
    var refuses: Set<String> = []
    /// It no longer takes a refresh token or a Page's token.
    var ended = false
    /// The 60 days of the Facebook login are over.
    var loginEnded = false
    /// Who is on Facebook, and the Instagram accounts linked to their Pages.
    var person = "fb_1", linked = ["lantern"]
    /// A business portfolio owns the Pages: they are not in the person's list.
    var portfolio = false
    /// What is out there: every post that got through.
    public private(set) var out: [Out] = []
    public struct Out: Equatable, Sendable { public var platform: Platform, title: String, caption: String, privacy: String, bytes: Data, publishAt: String? = nil }
    /// YouTube takes a video but not the time it goes public.
    var dropsTime = false
    /// A request whose name has this in it arrives, but its answer is lost, this many times.
    var lose: (what: String, times: Int) = ("", 0)
    /// A request whose name has this in it never arrives, this many times.
    var block: (what: String, times: Int) = ("", 0)
    /// A platform that refuses every video.
    var refusing: Set<Platform> = []
    /// Uploads under way are forgotten.
    var forgetful = false
    /// The channel's list does not show a new video yet.
    var unlisted = false
    /// A platform that has the post answers nothing any more.
    var muteOnceOut = false
    /// The Google project has no calls left for asking about videos.
    var overQuota = false
    /// YouTube answers with something that is not an answer.
    var garbled = false
    /// What YouTube says of a video it has.
    var state = "processed"
    /// The next Instagram upload breaks off halfway: what came is kept, the answer is lost.
    var cut = false
    /// What Instagram says of the next video it has: IN_PROGRESS keeps it waiting, ERROR turns it down.
    var verdict = "FINISHED"
    /// What Instagram says of a container for a while after it was published, and TikTok of a draft it has.
    var lag: (state: String, reads: Int) = ("", 0)
    /// TikTok: drafts by their id, and whether the person posted them on the phone.
    var postedOnPhone = false
    /// The upload's address ends with its last piece.
    var goneAfterEnd = false
    /// How many bytes TikTok's count is behind during a `lag`.
    var short = 0
    private var drafts: [String: Draft] = [:]
    private struct Draft { var address = "", total = 0, size = 0, count = 0, data = Data() }
    /// A published container is gone at once.
    var vanish = false
    private var containers: [String: Container] = [:]
    private struct Container { var caption = "", total = 0, data = Data(), state = "IN_PROGRESS", asked = 0, media: String? }
    /// How long every answer takes, so there is something to see in the app.
    public var delay = 0.0
    private var uploads: [String: Upload] = [:]
    private struct Upload { var title = "", caption = "", privacy = "", publishAt: String?, total = 0, data = Data(), id: String? }
    /// Requests with this in their name wait until it is cleared, and are counted. "renewal" is one for a new token.
    var hold = ""
    private(set) var held = 0
    private var codes: [String: (challenge: String, redirect: String)] = [:]
    private var made = 0

    public init() {}

    func set(_ change: @Sendable (isolated FakePlatforms) -> Void) { change(self) }

    private func key(_ what: String) -> String {
        made += 1
        let k = "\(what)-KEY\(made)-" + Nonce.make().prefix(24)
        keys.insert(k)
        return k
    }

    /// The person in the browser: allows it, and is sent back.
    @discardableResult public func browser(_ url: URL) async -> Bool {
        let q = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let code = key("code")
        codes[code] = (q["code_challenge"] ?? "", q["redirect_uri"] ?? "")
        guard let back = URL(string: "\(q["redirect_uri"] ?? "")?code=\(code)&state=\(q["state"] ?? "")") else { return false }
        _ = try? await URLSession.shared.data(from: back)
        return true
    }

    func send(_ r: URLRequest, body: Data?, sent: (@Sendable (Int64) -> Void)?) async throws -> Reply {
        let what = Self.name(r), full = what + (body.map { String(decoding: $0.prefix(2000), as: UTF8.self).contains("grant_type=refresh_token") } == true ? " renewal" : "")
        func waits() -> Bool { !hold.isEmpty && full.contains(hold) }
        if waits() { held += 1 }
        while waits() { try await Task.sleep(nanoseconds: 2_000_000) }
        if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1e9)) }
        if block.times > 0, what.contains(block.what) { block.times -= 1; throw PostProblem(.network, "the connection was lost") }
        let reply = try await answer(r, body: body)
        sent?(Int64(body?.count ?? 0))
        let host = r.url?.host ?? "", of: Platform = host.contains("google") ? .youtube : host.contains("tiktok") ? .tiktok : .instagram
        if muteOnceOut, out.contains(where: { $0.platform == of }) { throw PostProblem(.network, "the connection was lost") }
        if lose.times > 0, what.contains(lose.what) { lose.times -= 1; throw PostProblem(.network, "the connection was lost") }
        return reply
    }

    /// "PUT last /path": the request that carries the end of a file says so.
    private static func name(_ r: URLRequest) -> String {
        let range = r.value(forHTTPHeaderField: "Content-Range") ?? "", n = range.split { !$0.isNumber }.compactMap { Int($0) }
        return "\(r.httpMethod ?? "GET") \(range.contains("*") ? "ask " : n.count == 3 && n[1] + 1 == n[2] ? "last " : n.count == 3 ? "piece " : "")\(r.url!.path)"
    }

    private func answer(_ r: URLRequest, body: Data?) async throws -> Reply {
        let url = r.url!, host = url.host ?? "", method = r.httpMethod ?? "GET"
        calls.append(Self.name(r))
        var q = Dictionary((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { $1 }
        if r.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded", let body {
            q.merge((URLComponents(string: "?" + String(decoding: body, as: UTF8.self))?.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { $1 }
        }
        for k in ["client_secret"] { if let v = q[k] { keys.insert(v) } }
        switch (host, url.path) {
        case ("oauth2.googleapis.com", "/token"), ("open.tiktokapis.com", "/v2/oauth/token"):
            let google = host.hasPrefix("oauth2")
            if q["grant_type"] == "refresh_token" {
                guard !ended, keys.contains(q["refresh_token"] ?? "") else { return Self.json(400, ["error": "invalid_grant", "error_description": "gone"]) }
            } else {
                guard let c = codes.removeValue(forKey: q["code"] ?? ""), c.redirect == q["redirect_uri"] else { return Self.json(400, ["error": "invalid_grant", "error_description": "bad code"]) }
                let hash = Nonce.sha256(q["code_verifier"] ?? "")
                guard c.challenge == (google ? Nonce.base64url(hash) : hash.map { String(format: "%02x", $0) }.joined()) else { return Self.json(400, ["error": "invalid_grant", "error_description": "bad verifier"]) }
            }
            // TikTok ends the refresh token a renewal was made with.
            if !google, let old = q["refresh_token"] { keys.remove(old); spent.insert(old) }
            let scopes = (google ? Platform.youtube : .tiktok).scopes.filter { !refuses.contains($0) }.joined(separator: google ? " " : ",")
            return Self.json(200, ["access_token": key("access"), "refresh_token": key("refresh"), "expires_in": 3600, "scope": scopes])
        case ("oauth2.googleapis.com", "/revoke"), ("open.tiktokapis.com", "/v2/oauth/revoke"): return Self.json(200, [:])
        case ("www.googleapis.com", "/youtube/v3/channels"):
            return Self.json(200, ["items": [["id": "UC_lantern", "contentDetails": ["relatedPlaylists": ["uploads": "UU_lantern"]], "snippet": ["title": "Lantern Street Films", "customUrl": "@lanternstreet"]]]])
        case ("www.googleapis.com", "/upload/youtube/v3/videos"): return youtube(r, q, body ?? Data())
        case ("www.googleapis.com", "/youtube/v3/videos"):
            if overQuota { return Self.json(403, ["error": ["message": "quota", "errors": [["reason": "quotaExceeded"]]]]) }
            if garbled { return Reply(status: 200, body: Data("<html>".utf8)) }
            let asked = (q["id"] ?? "").split(separator: ",").map(String.init)
            return Self.json(200, ["items": uploads.values.filter { $0.id.map(asked.contains) == true }.map { u -> [String: Any] in
                ["id": u.id!, "status": ["uploadStatus": state, "privacyStatus": u.privacy].merging(u.publishAt.map { ["publishAt": $0] } ?? [:]) { $1 }, "fileDetails": ["fileSize": "\(u.data.count)"]]
            }])
        case ("www.googleapis.com", "/youtube/v3/playlistItems"):
            let now = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: "Z", with: ".123Z")
            return Self.json(200, ["items": unlisted ? [] : uploads.values.filter { $0.id != nil }.map { ["snippet": ["title": $0.title, "publishedAt": now, "resourceId": ["videoId": $0.id!]]] }])
        case ("open.tiktokapis.com", "/v2/user/info"):
            return Self.json(200, ["data": ["user": ["open_id": "tt_lantern", "display_name": "Lantern Street"]], "error": ["code": "ok"]])
        case ("open.tiktokapis.com", let path) where path.hasPrefix("/v2/post/publish/"), ("open-upload.tiktokapis.com", let path): return tiktok(r, path, q, body ?? Data())
        case ("graph.facebook.com", "/\(InstagramSignIn.version)/oauth/access_token"):
            if let code = q["code"] {
                guard let c = codes.removeValue(forKey: code), c.redirect == q["redirect_uri"] else { return Self.json(400, ["error": ["code": 100, "message": "bad code"]]) }
            }
            return Self.json(200, ["access_token": key("meta"), "expires_in": 5_184_000])
        case ("graph.facebook.com", "/\(InstagramSignIn.version)/me/permissions"):
            if method == "DELETE" { return loginEnded ? Self.json(400, ["error": ["code": 190, "message": "Session has expired"]]) : Self.json(200, ["success": true]) }
            return Self.json(200, ["data": Platform.instagram.scopes.map { ["permission": $0, "status": refuses.contains($0) ? "declined" : "granted"] }])
        case ("graph.facebook.com", "/\(InstagramSignIn.version)/me"): return Self.json(200, ["id": person])
        case ("rupload.facebook.com", _), ("graph.facebook.com", "/\(InstagramSignIn.version)/ig_lantern/media"), ("graph.facebook.com", "/\(InstagramSignIn.version)/ig_lantern/media_publish"):
            return try instagram(r, q, body ?? Data())
        case ("graph.facebook.com", let path) where path.hasPrefix("/\(InstagramSignIn.version)/container_") || path.hasPrefix("/\(InstagramSignIn.version)/media_"):
            return try instagram(r, q, Data())
        case ("graph.facebook.com", let path) where path.hasPrefix("/\(InstagramSignIn.version)/ig_"):
            let name = String(path.split(separator: "/").last!.dropFirst(3))
            if ended { return Self.json(400, ["error": ["code": 190, "message": "Session has expired"]]) }
            guard linked.contains(name) else { return Self.json(400, ["error": ["code": 100, "message": "Unsupported get request. Object does not exist"]]) }
            return Self.json(200, ["id": "ig_\(name)", "username": "\(name).street", "name": "\(name.capitalized) Street"])
        case ("graph.facebook.com", "/\(InstagramSignIn.version)/me/accounts"): return Self.json(200, ["data": portfolio ? [] : linked.map(facebookPage)])
        case ("graph.facebook.com", "/\(InstagramSignIn.version)/debug_token"):
            guard keys.contains(q["input_token"] ?? ""), let secret = q["access_token"]?.split(separator: "|").last, keys.contains(String(secret)) else { return Self.json(400, ["error": ["code": 190, "message": "Invalid OAuth access token"]]) }
            return Self.json(200, ["data": ["granular_scopes": [["scope": "pages_show_list", "target_ids": linked.map { "page_\($0)" }], ["scope": "instagram_basic", "target_ids": linked.map { "ig_\($0)" }]]]])
        case ("graph.facebook.com", let path) where path.hasPrefix("/\(InstagramSignIn.version)/page_"):
            guard let name = linked.first(where: { path.hasSuffix("/page_\($0)") }) else { return Self.json(400, ["error": ["code": 100, "message": "Object does not exist"]]) }
            return Self.json(200, facebookPage(name))
        default: return Self.json(404, ["error": ["message": "the fake has no \(url.path)"]])
        }
    }

    private func facebookPage(_ name: String) -> [String: Any] {
        ["id": "page_\(name)", "name": name, "access_token": key("page"), "instagram_business_account": ["id": "ig_\(name)", "username": "\(name).street", "name": "\(name.capitalized) Street"]]
    }

    private func tiktok(_ r: URLRequest, _ path: String, _ q: [String: String], _ body: Data) -> Reply {
        func no(_ status: Int, _ code: String) -> Reply { Self.json(status, ["error": ["code": code, "message": code]]) }
        if r.httpMethod == "PUT" {
            guard r.value(forHTTPHeaderField: "Authorization") == nil, let (id, d) = drafts.first(where: { $0.value.address == q["upload_id"] }), !forgetful, !(goneAfterEnd && d.data.count == d.total) else { return Reply(status: 404) }
            let n = (r.value(forHTTPHeaderField: "Content-Range") ?? "").split { !$0.isNumber }.compactMap { Int($0) }
            let have = ["content-range": "bytes 0-\(d.data.count - 1)/\(d.total)"]
            guard n.count == 3, n[0] == d.data.count else { return Reply(status: 416, headers: have) }
            let last = n[1] + 1 == d.total
            guard n[1] - n[0] + 1 == body.count, n[2] == d.total, last || body.count == d.size, (n[0] / d.size == d.count - 1) == last else { return Reply(status: 400) }
            drafts[id]!.data += body
            if last { out.append(Out(platform: .tiktok, title: "", caption: "", privacy: "draft", bytes: drafts[id]!.data)) }
            return Reply(status: last ? 201 : 206)
        }
        guard keys.contains(String((r.value(forHTTPHeaderField: "Authorization") ?? "").dropFirst(7))) else { return no(401, "access_token_invalid") }
        let v = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        if path.contains("init") {
            if refusing.contains(.tiktok) { return no(403, "spam_risk_too_many_pending_share") }
            let s = v["source_info"] as? [String: Any] ?? [:], total = s["video_size"] as? Int ?? 0, size = s["chunk_size"] as? Int ?? 0, count = s["total_chunk_count"] as? Int ?? 0
            guard s["source"] as? String == "FILE_UPLOAD", size > 0, count == max(1, total / size), total < 5_000_000 ? size == total : (5_000_000...64_000_000).contains(size) else { return no(400, "invalid_param") }
            let id = "v_inbox_file~\(drafts.count + 1)", address = key("upload")
            drafts[id] = Draft(address: address, total: total, size: size, count: count)
            return Self.json(200, ["data": ["publish_id": id, "upload_url": "https://open-upload.tiktokapis.com/video/?upload_id=\(address)"], "error": ["code": "ok"]])
        }
        guard let d = drafts[v["publish_id"] as? String ?? ""] else { return no(400, "invalid_publish_id") }
        if garbled { return Self.json(200, ["data": [:], "error": ["code": "ok"]]) }
        if d.data.count == d.total, lag.reads > 0 { lag.reads -= 1; return Self.json(200, ["data": ["status": lag.state, "uploaded_bytes": d.total - short], "error": ["code": "ok"]]) }
        let state = d.data.count < d.total ? "PROCESSING_UPLOAD" : verdict == "ERROR" ? "FAILED" : postedOnPhone ? "PUBLISH_COMPLETE" : "SEND_TO_USER_INBOX"
        return Self.json(200, ["data": ["status": state, "uploaded_bytes": d.data.count, "fail_reason": state == "FAILED" ? "frame_rate_check_failed" : ""], "error": ["code": "ok"]])
    }

    private func instagram(_ r: URLRequest, _ q: [String: String], _ body: Data) throws -> Reply {
        let path = r.url!.path, last = String(path.split(separator: "/").last!), post = r.httpMethod == "POST"
        let key = (r.value(forHTTPHeaderField: "Authorization") ?? "").split(separator: " ").last.map(String.init) ?? ""
        guard key.hasPrefix("page"), keys.contains(key) else { return Self.json(400, ["error": ["code": 190, "message": "Invalid OAuth access token"]]) }
        if r.url!.host == "rupload.facebook.com" {
            guard var c = containers[last] else { return Self.json(404, ["debug_info": ["retriable": false, "message": "no container"]]) }
            guard Int(r.value(forHTTPHeaderField: "offset") ?? "") == c.data.count, let total = Int(r.value(forHTTPHeaderField: "file_size") ?? "") else { return Self.json(400, ["debug_info": ["retriable": false, "message": "wrong offset"]]) }
            c.total = total
            c.data += cut ? body.prefix(body.count / 2) : body
            containers[last] = c
            if cut { cut = false; throw PostProblem(.network, "the connection was lost") }
            return Self.json(200, ["success": true, "message": "Upload successful."])
        }
        switch last {
        case "media" where post:
            if refusing.contains(.instagram) { return Self.json(400, ["error": ["code": 25, "error_subcode": 2_207_050, "message": "The Instagram account is restricted."]]) }
            guard q["upload_type"] == "resumable", q["media_type"] == "REELS" else { return Self.json(400, ["error": ["code": 100, "message": "video_url is missing"]]) }
            let id = "container_\(containers.count + 1)"
            containers[id] = Container(caption: q["caption"] ?? "")
            return Self.json(200, ["id": id, "uri": "https://rupload.facebook.com/ig-api-upload/\(InstagramSignIn.version)/\(id)"])
        case "media":
            let now = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: "Z", with: "+0000")
            return Self.json(200, ["data": unlisted ? [] : containers.values.compactMap { c in c.media.map { ["permalink": "https://www.instagram.com/reel/\($0)/", "caption": c.caption, "timestamp": now] } }])
        case "media_publish":
            guard let id = q["creation_id"], var c = containers[id], c.state != "EXPIRED" else { return Self.json(400, ["error": ["code": 24, "error_subcode": 2_207_008, "message": "The media builder does not exist or has been expired."]]) }
            guard c.state == "FINISHED" else { return Self.json(400, ["error": ["code": 9007, "error_subcode": 2_207_027, "message": "The media is not ready for publishing"]]) }
            (c.state, c.media) = ("PUBLISHED", "media_\(out.count + 1)")
            containers[id] = c
            out.append(Out(platform: .instagram, title: "", caption: c.caption, privacy: "public", bytes: c.data))
            return Self.json(200, ["id": c.media!])
        default:
            if last.hasPrefix("media_") { return Self.json(200, ["id": last, "permalink": "https://www.instagram.com/reel/\(last)/"]) }
            guard var c = containers[last], !(vanish && c.media != nil) else { return Self.json(400, ["error": ["code": 24, "error_subcode": 2_207_008, "message": "The media builder does not exist or has been expired."]]) }
            let whole = c.total > 0 && c.data.count == c.total
            // Ready the second time it is asked about.
            if whole, c.state == "IN_PROGRESS" { c.asked += 1; if c.asked > 1 { c.state = verdict } }
            containers[last] = c
            if c.media != nil, lag.reads > 0 { lag.reads -= 1; c.state = lag.state }
            return Self.json(200, ["id": last, "status_code": c.state, "status": c.state == "ERROR" ? "Error: 2207026" : c.state,
                                   "video_status": ["uploading_phase": ["status": whole ? "complete" : "in_progress", "bytes_transferred": c.data.count]]])
        }
    }

    private func youtube(_ r: URLRequest, _ q: [String: String], _ body: Data) -> Reply {
        guard keys.contains(String((r.value(forHTTPHeaderField: "Authorization") ?? "").dropFirst(7))) else { return Self.json(401, ["error": ["message": "Invalid Credentials"]]) }
        if r.httpMethod == "POST" {
            if refusing.contains(.youtube) { return Self.json(403, ["error": ["message": "no", "errors": [["reason": "uploadLimitExceeded"]]]]) }
            let v = (try? JSONSerialization.jsonObject(with: body)) as? [String: [String: Any]] ?? [:], id = key("upload")
            uploads[id] = Upload(title: v["snippet"]?["title"] as? String ?? "", caption: v["snippet"]?["description"] as? String ?? "",
                                 // As YouTube has it since November 2026.
                                 privacy: v["status"]?["privacyStatus"] as? String ?? "public", publishAt: dropsTime ? nil : v["status"]?["publishAt"] as? String, total: Int(r.value(forHTTPHeaderField: "X-Upload-Content-Length") ?? "") ?? 0)
            return Reply(status: 200, headers: ["location": "https://www.googleapis.com/upload/youtube/v3/videos?uploadType=resumable&upload_id=\(id)"])
        }
        guard !forgetful, let id = q["upload_id"], var u = uploads[id] else { return Reply(status: 404) }
        let n = (r.value(forHTTPHeaderField: "Content-Range") ?? "").split { !$0.isNumber }.compactMap { Int($0) }
        if n.count == 3, u.id == nil {
            guard n[0] == u.data.count, n[1] - n[0] + 1 == body.count, body.count % (256 << 10) == 0 || n[1] + 1 == n[2] else { return Self.json(400, ["error": ["message": "wrong range"]]) }
            u.data += body
            if u.data.count == u.total {
                u.id = "yt\(out.count + 1)"
                out.append(Out(platform: .youtube, title: u.title, caption: u.caption, privacy: u.privacy, bytes: u.data, publishAt: u.publishAt))
            }
            uploads[id] = u
        }
        if let v = u.id { return Self.json(200, ["id": v]) }
        return Reply(status: 308, headers: u.data.isEmpty ? [:] : ["range": "bytes=0-\(u.data.count - 1)"])
    }

    /// Refresh tokens a renewal ended.
    private(set) var spent: Set<String> = []

    static func json(_ status: Int, _ body: [String: Any]) -> Reply { Reply(status: status, headers: ["content-type": "application/json"], body: (try? JSONSerialization.data(withJSONObject: body)) ?? Data()) }
}

extension Accounts {
    /// Accounts at the fake platforms.
    public init(book: AccountBook, secrets: any SecretStore, fake: FakePlatforms) { self.init(book: book, secrets: secrets, web: fake as any Transport) }
}

#endif
