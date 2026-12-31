import CryptoKit
import Foundation
@preconcurrency import Network

/// Waits on this Mac for the browser to come back from one sign-in, then
/// closes. Listens on 127.0.0.1 only.
final class Loopback: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "bombilla.signin")
    private let state: String
    private var waiting: CheckedContinuation<[String: String], Error>?
    private var result: Result<[String: String], Error>?

    init(state: String) throws {
        self.state = state
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: p)
    }

    /// Returns the free port it was given.
    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [weak self] c in
            guard let self else { return c.cancel() }
            c.start(queue: queue)
            read(c, Data())
        }
        return try await withCheckedThrowingContinuation { done in
            nonisolated(unsafe) var told = false
            listener.stateUpdateHandler = { [weak listener] s in
                guard !told, let listener else { return }
                switch s {
                case .ready where listener.port != nil: told = true; done.resume(returning: listener.port!.rawValue)
                case .ready, .failed, .waiting: told = true; listener.cancel(); done.resume(throwing: PostProblem(.network, "Bombilla could not listen for the browser on this Mac"))
                case .cancelled: told = true; done.resume(throwing: CancellationError())
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    /// What the browser brought back, or an error after `timeout` seconds.
    func answer(timeout: Double) async throws -> [String: String] {
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.finish(.failure(PostProblem(.cancelled, "nobody signed in in time. Try again"))) }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                queue.async { [self] in
                    if let result { c.resume(with: result) } else { waiting = c }
                }
            }
        } onCancel: { queue.async { [self] in finish(.failure(CancellationError())) } }
    }

    func stop() { queue.async { [self] in finish(.failure(CancellationError())) } }

    private func finish(_ r: Result<[String: String], Error>) {
        guard result == nil else { return }
        result = r
        listener.cancel()
        waiting?.resume(with: r)
        waiting = nil
    }

    private func read(_ c: NWConnection, _ before: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            guard let self else { return c.cancel() }
            let all = before + (data ?? Data())
            if all.range(of: Data("\r\n\r\n".utf8)) != nil { return take(all, c) }
            if done || error != nil || all.count > 65_536 { return c.cancel() }
            read(c, all)
        }
    }

    private func take(_ request: Data, _ c: NWConnection) {
        let line = String(decoding: request.prefix { $0 != 13 }, as: UTF8.self).split(separator: " ")
        guard line.count >= 2, line[0] == "GET", let parts = URLComponents(string: String(line[1])), parts.path == "/callback/" else { return reply(c, "404 Not Found", "Not found") }
        let query = Dictionary((parts.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { $1 }
        // Any page in the browser can call this address. Only the sign-in we
        // started knows the state; the rest is ignored and the wait goes on.
        guard query["state"] == state else { return reply(c, "400 Bad Request", "This is not the sign-in Bombilla started") }
        reply(c, "200 OK", query["code"] == nil ? "Not signed in. Go back to Bombilla" : "Thank you. Go back to Bombilla")
        finish(.success(query))
    }

    private func reply(_ c: NWConnection, _ status: String, _ words: String) {
        let page = "<!doctype html><meta charset=utf-8><meta name=referrer content=no-referrer><title>Bombilla</title><script>history.replaceState(null,'','/')</script><body style=\"font:600 20px -apple-system;background:#121110;color:#f4f0ea;display:grid;place-items:center;height:100vh;margin:0\">\(words)</body>"
        c.send(content: Data("HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nContent-Length: \(page.utf8.count)\r\nConnection: close\r\n\r\n\(page)".utf8),
               completion: .contentProcessed { _ in c.cancel() })
    }
}

/// Random text for a sign-in's state and PKCE verifier.
enum Nonce {
    static func make() -> String {
        var g = SystemRandomNumberGenerator()
        return base64url(Data((0..<48).map { _ in UInt8.random(in: 0...255, using: &g) }))
    }

    static func base64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func sha256(_ s: String) -> Data { Data(SHA256.hash(data: Data(s.utf8))) }
}
