import EditorKit
import Foundation

/// Google's sign-in for installed apps: https://developers.google.com/identity/protocols/oauth2/native-app
struct YouTubeSignIn: SignIn {
    private static let token = "https://oauth2.googleapis.com/token"

    func page(_ app: AppKeys, redirect: String, state: String, verifier: String) -> URL {
        Network.url("https://accounts.google.com/o/oauth2/v2/auth", [
            "client_id": app.id, "redirect_uri": redirect, "response_type": "code", "scope": Platform.youtube.scopes.joined(separator: " "),
            "state": state, "code_challenge": Nonce.base64url(Nonce.sha256(verifier)), "code_challenge_method": "S256",
            // Without these a second sign-in gives no refresh token.
            "access_type": "offline", "prompt": "consent select_account",
        ])
    }

    func exchange(_ code: String, _ app: AppKeys, redirect: String, verifier: String, _ web: any Transport) async throws -> (Tokens, granted: Set<String>?) {
        let r = try await web.post(Self.token, form: ["client_id": app.id, "client_secret": app.secret, "code": code, "code_verifier": verifier,
                                                      "grant_type": "authorization_code", "redirect_uri": redirect])
        let t = try Self.read(r, keeping: nil)
        guard t.refresh != nil else { throw PostProblem(.refused, "Google gave a sign-in that ends in an hour. Connect again") }
        return (t, r.json["scope"]?.stringValue.map { Set($0.split(separator: " ").map(String.init)) })
    }

    func refresh(_ t: Tokens, _ app: AppKeys, _ web: any Transport) async throws -> Tokens {
        guard let refresh = t.refresh else { throw PostProblem(.signIn, "The sign-in ended. Connect again") }
        return try Self.read(try await web.post(Self.token, form: ["client_id": app.id, "client_secret": app.secret, "refresh_token": refresh, "grant_type": "refresh_token"]), keeping: refresh)
    }

    private static func read(_ r: Reply, keeping refresh: String?) throws -> Tokens {
        if let a = r.json["access_token"]?.stringValue {
            return Tokens(access: a, refresh: r.json["refresh_token"]?.stringValue ?? refresh, expires: Date(timeIntervalSinceNow: r.json["expires_in"]?.doubleValue ?? 3600))
        }
        let e = r.json["error"]?.stringValue, why = r.json["error_description"]?.stringValue ?? e ?? "status \(r.status)"
        switch e {
        case "invalid_grant": throw PostProblem(.signIn, "Google ended the sign-in. Connect again. If this happens every week, the Google project is still in Testing: press Publish app under Audience")
        case "invalid_client", "unauthorized_client": throw PostProblem(.signIn, "Google does not know this Client ID and secret. Check them under Accounts")
        default: throw PostProblem(r.status >= 500 || r.status == 429 ? .busy : .refused, "Google did not sign you in: \(why)")
        }
    }

    func who(_ t: Tokens, _ app: AppKeys?, _ web: any Transport) async throws -> [(remote: String, name: String, handle: String?, tokens: Tokens)] {
        let r = try await web.get("https://www.googleapis.com/youtube/v3/channels", ["part": "snippet", "mine": "true"], bearer: t.access)
        guard r.ok else { throw Self.problem(r) }
        guard let c = r.json["items"]?.arrayValue?.first, let id = c["id"]?.stringValue else { throw PostProblem(.refused, "this Google account has no YouTube channel. Create one on youtube.com, or choose the channel's own account") }
        return [(id, c["snippet"]?["title"]?.stringValue ?? "YouTube channel", c["snippet"]?["customUrl"]?.stringValue, t)]
    }

    func revoke(_ t: Tokens, _ app: AppKeys?, _ web: any Transport) async throws {
        let r = try await web.post("https://oauth2.googleapis.com/revoke", form: ["token": t.refresh ?? t.access])
        // 400: it had ended already.
        guard r.ok || r.status == 400 else { throw PostProblem(.busy, "status \(r.status)") }
    }

    /// An error of the YouTube Data API, in words that say what to do.
    static func problem(_ r: Reply) -> PostProblem {
        let e = r.json["error"], reason = e?["errors"]?.arrayValue?.first?["reason"]?.stringValue ?? "", why = e?["message"]?.stringValue ?? "status \(r.status)"
        switch (r.status, reason) {
        case (_, "insufficientPermissions"): return PostProblem(.permission, "YouTube was connected without a permission it needs. Connect again and leave every box ticked")
        case (_, "accessNotConfigured"): return PostProblem(.refused, "YouTube Data API v3 is off in your Google project. Turn it on, wait a few minutes and try again")
        case (_, "youtubeSignupRequired"): return PostProblem(.refused, "this Google account has no YouTube channel yet. Create one on youtube.com")
        case (401, _): return PostProblem(.signIn, "YouTube ended the sign-in. Connect again")
        case (_, "uploadLimitExceeded"): return PostProblem(.spent, "this channel has uploaded as many videos as YouTube allows for now. Try again tomorrow")
        case (_, "quotaExceeded"), (_, "dailyLimitExceeded"): return PostProblem(.spent, "your Google project has used up today's allowance. It starts again at midnight Pacific time")
        case (429, _), (500..., _): return PostProblem(.busy, "YouTube is busy: \(why)")
        default: return PostProblem(.refused, "YouTube said: \(why)")
        }
    }
}
