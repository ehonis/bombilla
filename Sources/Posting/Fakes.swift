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
    /// Refresh tokens it no longer takes.
    var ended = false
    private var codes: [String: (challenge: String, redirect: String)] = [:]
    private var made = 0

    public init() {}

    func set(refuses: Set<String> = [], ended: Bool = false) { (self.refuses, self.ended) = (refuses, ended) }

    private func key(_ what: String) -> String {
        made += 1
        let k = "\(what)-KEY\(made)-" + Nonce.make().prefix(24)
        keys.insert(k)
        return k
    }

    /// The person in the browser: allows it, and is sent back.
    public func browser(_ url: URL) async {
        let q = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let code = key("code")
        codes[code] = (q["code_challenge"] ?? "", q["redirect_uri"] ?? "")
        guard let back = URL(string: "\(q["redirect_uri"] ?? "")?code=\(code)&state=\(q["state"] ?? "")") else { return }
        _ = try? await URLSession.shared.data(from: back)
    }

    func send(_ r: URLRequest, body: Data?, sent: (@Sendable (Int64) -> Void)?) async throws -> Reply {
        let url = r.url!, host = url.host ?? "", method = r.httpMethod ?? "GET"
        calls.append("\(method) \(url.path)")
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
            return Self.json(200, ["items": [["id": "UC_lantern", "snippet": ["title": "Lantern Street Films", "customUrl": "@lanternstreet"]]]])
        case ("open.tiktokapis.com", "/v2/user/info"):
            return Self.json(200, ["data": ["user": ["open_id": "tt_lantern", "display_name": "Lantern Street"]], "error": ["code": "ok"]])
        case ("graph.facebook.com", "/\(InstagramSignIn.version)/oauth/access_token"):
            if let code = q["code"] {
                guard let c = codes.removeValue(forKey: code), c.redirect == q["redirect_uri"] else { return Self.json(400, ["error": ["code": 100, "message": "bad code"]]) }
            }
            return Self.json(200, ["access_token": key("meta"), "expires_in": 5_184_000])
        case ("graph.facebook.com", "/\(InstagramSignIn.version)/me/permissions"):
            if method == "DELETE" { return Self.json(200, ["success": true]) }
            return Self.json(200, ["data": Platform.instagram.scopes.map { ["permission": $0, "status": refuses.contains($0) ? "declined" : "granted"] }])
        case ("graph.facebook.com", "/\(InstagramSignIn.version)/me/accounts"):
            if ended { return Self.json(400, ["error": ["code": 190, "message": "Session has expired"]]) }
            return Self.json(200, ["data": [["id": "1", "name": "Lantern", "access_token": key("page"), "instagram_business_account": ["id": "ig_lantern", "username": "lantern.street", "name": "Lantern Street"]]]])
        default: return Self.json(404, ["error": ["message": "the fake has no \(url.path)"]])
        }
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
