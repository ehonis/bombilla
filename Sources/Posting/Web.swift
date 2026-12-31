import EditorCore
import EditorKit
import Foundation

/// What went wrong, in words for the person, and what can be done about it.
public struct PostProblem: Error, Codable, Equatable, Sendable, CustomStringConvertible, LocalizedError {
    public enum Kind: String, Codable, Sendable {
        /// The sign-in ended: connect again.
        case signIn
        /// Signed in, but a permission was not given.
        case permission
        /// No answer: whether it arrived is not known.
        case network
        /// The platform is in trouble or asks to wait.
        case busy
        /// The platform said no.
        case refused
        /// No more for today. Nothing is wrong with the sign-in.
        case spent
        case keychain
        case cancelled
    }

    public var kind: Kind
    public var message: String

    public init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = Self.clean(message)
    }

    public var description: String { message }
    public var errorDescription: String? { message }

    /// Platforms write these messages, so anything that could be a key is cut
    /// out before a person, a file or an agent sees it.
    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: #"(?i)((?:access_|refresh_|exchange_|id_)?token|client_secret|secret|upload_id)(["']?\s*[=:]\s*["']?)[^\s&"',}]+"#, with: "$1$2…", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\b(bearer|oauth)\s+[^\s"',}]{8,}"#, with: "$1 …", options: .regularExpression)
            // Google's refresh tokens and codes have slashes in them.
            .replacingOccurrences(of: #"\b(1//|4/)[A-Za-z0-9_\-/]{8,}"#, with: "…", options: .regularExpression)
            .replacingOccurrences(of: #"\bcode=[^\s&"']+"#, with: "code=…", options: .regularExpression)
            .replacingOccurrences(of: #"[A-Za-z0-9_\-.|~+%]{32,}"#, with: "…", options: .regularExpression)
    }
}

struct Reply: Sendable {
    var status: Int
    /// Names in lower case.
    var headers: [String: String] = [:]
    var body = Data()

    var json: JSONValue { (try? JSONValue.parse(body)) ?? .null }
    var ok: Bool { (200..<300).contains(status) }
}

/// Sends one request. Tests and debug builds put a fake in its place.
protocol Transport: Sendable {
    /// Throws a `.network` problem when no answer came.
    func send(_ request: URLRequest, body: Data?, sent: (@Sendable (Int64) -> Void)?) async throws -> Reply
}

extension Transport {
    func get(_ url: String, _ query: KeyValuePairs<String, String> = [:], bearer: String? = nil) async throws -> Reply {
        var r = URLRequest(url: Self.url(url, query))
        if let bearer { r.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        return try await send(r, body: nil, sent: nil)
    }

    func post(_ url: String, form: KeyValuePairs<String, String>, bearer: String? = nil) async throws -> Reply {
        var r = URLRequest(url: URL(string: url)!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        if let bearer { r.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        return try await send(r, body: Data(Self.encoded(form).utf8), sent: nil)
    }

    static func url(_ url: String, _ query: KeyValuePairs<String, String>) -> URL {
        URL(string: query.isEmpty ? url : "\(url)?\(encoded(query))")!
    }

    static func encoded(_ pairs: KeyValuePairs<String, String>) -> String {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return pairs.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: plain) ?? "")" }.joined(separator: "&")
    }
}

/// The real network. Nothing is cached or kept, and no redirect is followed:
/// a token goes to the host it was meant for or nowhere.
struct Network: Transport {
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 60
        c.timeoutIntervalForResource = 3600
        c.httpShouldSetCookies = false
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    func send(_ request: URLRequest, body: Data?, sent: (@Sendable (Int64) -> Void)?) async throws -> Reply {
        let watcher = Watcher(sent: sent)
        do {
            let (data, response) = if let body { try await session.upload(for: request, from: body, delegate: watcher) } else { try await session.data(for: request, delegate: watcher) }
            guard let r = response as? HTTPURLResponse else { throw PostProblem(.network, "no answer") }
            var headers: [String: String] = [:]
            for (k, v) in r.allHeaderFields { headers["\(k)".lowercased()] = "\(v)" }
            return Reply(status: r.statusCode, headers: headers, body: data)
        } catch is CancellationError {
            throw CancellationError()
        } catch let e as PostProblem {
            throw e
        } catch {
            // Never the error itself: it carries the address, and with it what was in the query.
            guard let e = error as? URLError else { throw PostProblem(.network, "the connection to \(request.url?.host ?? "the platform") was lost") }
            if e.code == .cancelled { throw CancellationError() }
            let what = e.code == .notConnectedToInternet ? "this Mac is offline" : e.code == .timedOut ? "no answer in time" : "the connection to \(request.url?.host ?? "the platform") was lost"
            throw PostProblem(.network, what)
        }
    }

    private final class Watcher: NSObject, URLSessionTaskDelegate, Sendable {
        let sent: (@Sendable (Int64) -> Void)?
        init(sent: (@Sendable (Int64) -> Void)?) { self.sent = sent }
        func urlSession(_ s: URLSession, task: URLSessionTask, didSendBodyData bytes: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) { sent?(totalBytesSent) }
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
}
