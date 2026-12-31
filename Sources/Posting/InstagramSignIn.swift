import EditorKit
import Foundation

/// Instagram through Facebook Login: the only sign-in Meta documents an
/// upload from this Mac for (`upload_type=resumable`). With Instagram's own
/// login a video has to be on a public address first.
struct InstagramSignIn: SignIn {
    static let version = "v27.0"
    static let graph = "https://graph.facebook.com/\(version)"

    func page(_ app: AppKeys, redirect: String, state: String, verifier: String) -> URL {
        Network.url("https://www.facebook.com/\(Self.version)/dialog/oauth", [
            "client_id": app.id, "redirect_uri": redirect, "response_type": "code", "scope": Platform.instagram.scopes.joined(separator: ","), "state": state,
            // Asks again for what was not allowed the last time.
            "auth_type": "rerequest",
        ])
    }

    func exchange(_ code: String, _ app: AppKeys, redirect: String, verifier: String, _ web: any Transport) async throws -> (Tokens, granted: Set<String>?) {
        let first = try await web.get("\(Self.graph)/oauth/access_token", ["client_id": app.id, "client_secret": app.secret, "redirect_uri": redirect, "code": code])
        guard let short = first.json["access_token"]?.stringValue else { throw Self.problem(first) }
        // The first token lasts an hour or two. A Page's token got with the
        // 60-day one has no end date, so there is nothing to renew.
        let second = try await web.get("\(Self.graph)/oauth/access_token", ["grant_type": "fb_exchange_token", "client_id": app.id, "client_secret": app.secret, "fb_exchange_token": short])
        guard let long = second.json["access_token"]?.stringValue else { throw Self.problem(second) }
        let me = try await web.get("\(Self.graph)/me", ["fields": "id"], bearer: long)
        guard let person = me.json["id"]?.stringValue else { throw Self.problem(me) }
        let p = try await web.get("\(Self.graph)/me/permissions", bearer: long)
        guard p.ok else { throw Self.problem(p) }
        let granted = (p.json["data"]?.arrayValue ?? []).filter { $0["status"]?.stringValue == "granted" }.compactMap { $0["permission"]?.stringValue }
        return (Tokens(access: long, login: long, person: person), Set(granted))
    }

    func who(_ t: Tokens, _ app: AppKeys?, _ web: any Transport) async throws -> [(remote: String, name: String, handle: String?, tokens: Tokens)] {
        let fields = "name,access_token,instagram_business_account{id,username,name}"
        let r = try await web.get("\(Self.graph)/me/accounts", ["fields": fields, "limit": "100"], bearer: t.access)
        guard r.ok else { throw Self.problem(r) }
        var pages = r.json["data"]?.arrayValue ?? []
        if let app, !pages.contains(where: { $0["instagram_business_account"] != nil }) {
            // The list leaves out Pages that a business portfolio owns. The sign-in
            // itself says which ones the person ticked, and each can be asked for.
            for id in try await ticked(t, app, web) where !pages.contains(where: { $0["id"]?.stringValue == id }) {
                let p = try await web.get("\(Self.graph)/\(id)", ["fields": fields], bearer: t.access)
                guard p.ok else { throw PostProblem(.refused, "you ticked a Page, but Facebook does not hand it over. \(Self.problem(p).message)") }
                guard p.json["access_token"] != nil else { throw PostProblem(.refused, "you ticked the Page \(p.json["name"]?.stringValue ?? id), but Facebook gives no key for it. You need full control of the Page: look in its settings under Page access") }
                pages.append(p.json)
            }
        }
        let linked = pages.compactMap { p -> (remote: String, name: String, handle: String?, tokens: Tokens)? in
            guard let ig = p["instagram_business_account"], let id = ig["id"]?.stringValue, let token = p["access_token"]?.stringValue else { return nil }
            let user = ig["username"]?.stringValue
            return (id, ig["name"]?.stringValue ?? user ?? "Instagram", user.map { "@\($0)" }, Tokens(access: token, login: t.login, person: t.person))
        }
        guard !linked.isEmpty else {
            throw PostProblem(.refused, pages.isEmpty
                ? "Facebook gave Bombilla no Page. Connect again as yourself, not as the Page, and tick your Page and your Instagram account when Facebook asks. If it does not ask, choose Edit access there"
                : "no Instagram account is linked to your Page. In Instagram choose a Creator or Business account, link it in the Page's settings, and connect again")
        }
        return linked
    }

    /// The Pages the person chose at sign-in, by id.
    private func ticked(_ t: Tokens, _ app: AppKeys, _ web: any Transport) async throws -> [String] {
        let r = try await web.get("\(Self.graph)/debug_token", ["input_token": t.access, "access_token": "\(app.id)|\(app.secret)"])
        guard r.ok else { throw Self.problem(r) }
        let ids = (r.json["data"]?["granular_scopes"]?.arrayValue ?? []).filter { $0["scope"]?.stringValue?.hasPrefix("pages_") == true }
            .flatMap { $0["target_ids"]?.arrayValue ?? [] }.compactMap { $0.stringValue ?? $0.intValue.map(String.init) }
        // Each becomes a part of an address.
        return Set(ids.filter { $0.range(of: "^[A-Za-z0-9_]+$", options: .regularExpression) != nil }).sorted()
    }

    /// With the Page's own token: the login it came from ends after 60 days, and the Page's token does not.
    func look(_ remote: String, _ t: Tokens, _ web: any Transport) async throws -> (name: String, handle: String?) {
        let r = try await web.get("\(Self.graph)/\(remote)", ["fields": "username,name"], bearer: t.access)
        guard r.ok, let user = r.json["username"]?.stringValue else { throw Self.problem(r) }
        return (r.json["name"]?.stringValue ?? user, "@\(user)")
    }

    func refresh(_ t: Tokens, _ app: AppKeys, _ web: any Transport) async throws -> Tokens { t }

    func revoke(_ t: Tokens, _ app: AppKeys?, _ web: any Transport) async throws {
        guard let login = t.login else { return }
        var r = URLRequest(url: URL(string: "\(Self.graph)/me/permissions")!)
        r.httpMethod = "DELETE"
        r.setValue("Bearer \(login)", forHTTPHeaderField: "Authorization")
        let reply = try await web.send(r, body: nil, sent: nil)
        guard reply.ok else { throw PostProblem(.busy, "status \(reply.status)") }
    }

    /// An error of the Graph API, in words that say what to do.
    static func problem(_ r: Reply) -> PostProblem {
        let e = r.json["error"], code = e?["code"]?.intValue ?? 0
        let why = [e?["error_user_title"]?.stringValue, e?["error_user_msg"]?.stringValue ?? e?["message"]?.stringValue].compactMap(\.self).joined(separator: ": ")
        // The same code 4 also says "too many calls".
        if e?["error_subcode"]?.intValue == 2_207_051 { return PostProblem(.refused, "Instagram stopped this as possible spam: \(why)") }
        switch code {
        case 190, 102, 463, 467: return PostProblem(.signIn, "Meta ended the sign-in. Connect again")
        case 10, 200...299: return PostProblem(.permission, "Meta says a permission is missing. Connect again and allow everything. \(why)")
        case 101, 1 where why.contains("client secret"): return PostProblem(.signIn, "Meta does not know this App ID and secret. Check them under Accounts")
        case -1, 1, 2, 4, 17, 32, 613: return PostProblem(.busy, "Instagram is busy: \(why)")
        case 9: return PostProblem(.refused, "this account has made as many posts through apps as Instagram allows in 24 hours. Try again tomorrow")
        default: return PostProblem(r.status >= 500 ? .busy : .refused, "Instagram said: \(why.isEmpty ? "status \(r.status)" : why)")
        }
    }
}
