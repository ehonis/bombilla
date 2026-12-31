import EditorKit
import Foundation

/// TikTok's Login Kit for desktop: https://developers.tiktok.com/doc/login-kit-desktop
struct TikTokSignIn: SignIn {
    static let api = "https://open.tiktokapis.com/v2"

    func page(_ app: AppKeys, redirect: String, state: String, verifier: String) -> URL {
        Network.url("https://www.tiktok.com/v2/auth/authorize/", [
            "client_key": app.id, "redirect_uri": redirect, "response_type": "code", "scope": Platform.tiktok.scopes.joined(separator: ","), "state": state,
            // In hex, unlike everyone else's base64.
            "code_challenge": Nonce.sha256(verifier).map { String(format: "%02x", $0) }.joined(), "code_challenge_method": "S256",
            // Shows its page even to someone signed in there, so another account can be chosen.
            "disable_auto_auth": "1",
        ])
    }

    func exchange(_ code: String, _ app: AppKeys, redirect: String, verifier: String, _ web: any Transport) async throws -> (Tokens, granted: Set<String>?) {
        let r = try await web.post("\(Self.api)/oauth/token/", form: ["client_key": app.id, "client_secret": app.secret, "code": code, "code_verifier": verifier,
                                                                     "grant_type": "authorization_code", "redirect_uri": redirect])
        return (try Self.read(r), r.json["scope"]?.stringValue.map { Set($0.split(separator: ",").map(String.init)) })
    }

    func refresh(_ t: Tokens, _ app: AppKeys, _ web: any Transport) async throws -> Tokens {
        guard let refresh = t.refresh else { throw PostProblem(.signIn, "The sign-in ended. Connect again") }
        return try Self.read(try await web.post("\(Self.api)/oauth/token/", form: ["client_key": app.id, "client_secret": app.secret, "grant_type": "refresh_token", "refresh_token": refresh]))
    }

    private static func read(_ r: Reply) throws -> Tokens {
        if let a = r.json["access_token"]?.stringValue, let refresh = r.json["refresh_token"]?.stringValue {
            return Tokens(access: a, refresh: refresh, expires: Date(timeIntervalSinceNow: r.json["expires_in"]?.doubleValue ?? 7200))
        }
        let e = r.json["error"]?.stringValue, why = r.json["error_description"]?.stringValue ?? "status \(r.status)"
        switch e {
        case "invalid_grant": throw PostProblem(.signIn, "TikTok ended the sign-in. Connect again")
        case "invalid_client": throw PostProblem(.signIn, "TikTok does not know this Client key and secret. Check them under Accounts: a sandbox has its own")
        case "server_error", "temporarily_unavailable": throw PostProblem(.busy, "TikTok is busy: \(why)")
        default: throw PostProblem(r.status >= 500 || r.status == 429 ? .busy : .refused, "TikTok did not sign you in: \(why)")
        }
    }

    func who(_ t: Tokens, _ app: AppKeys?, _ web: any Transport) async throws -> [(remote: String, name: String, handle: String?, tokens: Tokens)] {
        let r = try await web.get("\(Self.api)/user/info/", ["fields": "open_id,display_name"], bearer: t.access)
        guard r.ok, let u = r.json["data"]?["user"], let id = u["open_id"]?.stringValue else { throw Self.problem(r) }
        return [(id, u["display_name"]?.stringValue ?? "TikTok account", nil, t)]
    }

    func revoke(_ t: Tokens, _ app: AppKeys?, _ web: any Transport) async throws {
        guard let app else { throw PostProblem(.signIn, "no app key") }
        let r = try await web.post("\(Self.api)/oauth/revoke/", form: ["client_key": app.id, "client_secret": app.secret, "token": t.access])
        // It answers 200 to a refusal too, with the reason inside.
        guard r.ok, r.json["error"] == nil else { throw PostProblem(.busy, "status \(r.status)") }
    }

    /// An error of TikTok's API, in words that say what to do.
    static func problem(_ r: Reply) -> PostProblem {
        let code = r.json["error"]?["code"]?.stringValue ?? "", why = r.json["error"]?["message"]?.stringValue ?? "status \(r.status)"
        switch code {
        case "access_token_invalid": return PostProblem(.signIn, "TikTok ended the sign-in. Connect again")
        case "scope_not_authorized", "scope_permission_missed": return PostProblem(.permission, "TikTok was connected without a permission it needs. Connect again and allow everything")
        case "spam_risk_too_many_pending_share": return PostProblem(.refused, "five drafts from the last 24 hours wait in your TikTok inbox, and TikTok takes no more. Post or delete one there first")
        case "spam_risk_user_banned_from_posting": return PostProblem(.refused, "TikTok does not let this account post right now")
        case "rate_limit_exceeded": return PostProblem(.busy, "TikTok asks to wait a minute")
        default: return PostProblem(r.status >= 500 ? .busy : .refused, "TikTok said: \(why)")
        }
    }
}
