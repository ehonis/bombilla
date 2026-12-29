import Foundation

/// `bombilla mcp`: MCP over standard input and output, passed on to the
/// running app. The app listens on this Mac only and asks for its token, so
/// an agent on another machine comes in over ssh and talks to this.
public struct Bridge: Sendable {
    let settings: URL
    let launch: Bool
    let session: URLSession

    /// `settings`: the folder with settings.json, read again for every
    /// message, so a restarted app with another port or token is found.
    public init(settings: URL, launch: Bool) {
        self.settings = settings
        self.launch = launch
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 3600   // a tool may wait for a render
        c.httpMaximumConnectionsPerHost = 16
        c.connectionProxyDictionary = [:]
        session = URLSession(configuration: c)
    }

    public func run() async {
        let out = Output(), client = UUID().uuidString.lowercased()
        // Tool calls go in the order they came, as an edit may build on the
        // one before; a ping is answered while one is running.
        var call: Task<Void, Never>?
        await withTaskGroup(of: Void.self) { group in
            for await data in StdioTransport.messages() {
                if Self.method(data) == "initialize" {
                    // Everything else waits for this one, as the protocol asks.
                    if launch, await !reachable() { await open() }
                    await out.write(await send(data, client: client))
                } else if Self.method(data) == "tools/call" {
                    let before = call
                    let next = Task {
                        await before?.value
                        await out.write(await send(data, client: client))
                    }
                    call = next
                    group.addTask { await next.value }
                } else {
                    group.addTask { await out.write(await send(data, client: client)) }
                }
            }
        }
    }

    private static func object(_ data: Data) -> [String: Any]? { try? JSONSerialization.jsonObject(with: data) as? [String: Any] }
    private static func method(_ data: Data) -> String? { object(data)?["method"] as? String }

    private struct Server { var url: URL, token: String }

    private func server() throws -> Server {
        struct File: Decodable { struct MCP: Decodable { var port: Int, token: String }; var mcp: MCP }
        let f = try JSONDecoder().decode(File.self, from: Data(contentsOf: settings.appendingPathComponent("settings.json")))
        return Server(url: URL(string: "http://127.0.0.1:\(f.mcp.port)/mcp")!, token: f.mcp.token)
    }

    private func post(_ body: Data, client: String) async throws -> (Int, Data) {
        let s = try server()
        var r = URLRequest(url: s.url)
        r.httpMethod = "POST"
        r.httpBody = body
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("Bearer \(s.token)", forHTTPHeaderField: "Authorization")
        r.setValue(client, forHTTPHeaderField: "Mcp-Session-Id")
        let (data, response) = try await session.data(for: r)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    /// The app's reply, or an error reply when it cannot be reached.
    private func send(_ body: Data, client: String) async -> Data? {
        let message = Self.object(body)
        let id = message?["id"], isCall = message?["method"] as? String == "tools/call"
        func reply(_ text: String) -> Data? {
            guard let id else { return nil }   // a notification gets no answer
            // A failed tool call is a result the agent reads; anything else is a protocol error.
            let answer: [String: Any] = isCall
                ? ["jsonrpc": "2.0", "id": id, "result": ["isError": true, "content": [["type": "text", "text": text]]]]
                : ["jsonrpc": "2.0", "id": id, "error": ["code": -32000, "message": text]]
            return try? JSONSerialization.data(withJSONObject: answer)
        }
        do {
            let (status, data) = try await post(body, client: client)
            switch status {
            case 200: return data
            case 202: return nil
            case 401: return reply("Bombilla refused the token in \(settings.path)/settings.json: another program or another user's Bombilla has its port")
            default: return reply("Bombilla answered with status \(status)")
            }
        } catch {
            let lost = (error as? URLError)?.code == .networkConnectionLost
            return reply(lost
                ? "Bombilla closed while it was working on this. Open it again (open -a Bombilla), then check what was done before you retry"
                : "Bombilla is not open on this Mac. Open it (open -a Bombilla) and call again")
        }
    }

    private func reachable() async -> Bool {
        (try? await post(Data(#"{"jsonrpc":"2.0","id":0,"method":"ping"}"#.utf8), client: "bridge-ping"))?.0 == 200
    }

    /// Opens the app this tool belongs to, behind the other windows, and
    /// waits until it answers.
    private func open() async {
        let tool = Bundle.main.executableURL?.resolvingSymlinksInPath()
        let app = tool?.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-g"] + (app?.pathExtension == "app" ? ["-a", app!.path] : ["-b", "app.bombilla.editor"])
        if let home = ProcessInfo.processInfo.environment["BOMBILLA_HOME"] { p.arguments! += ["--env", "BOMBILLA_HOME=\(home)"] }
        p.standardOutput = FileHandle.nullDevice
        do { try p.run() } catch { return }
        for _ in 0..<75 {
            if await reachable() { return }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }
}

/// Writes whole lines, one at a time.
private actor Output {
    func write(_ reply: Data?) {
        guard var reply else { return }
        reply.append(0x0A)
        FileHandle.standardOutput.write(reply)
    }
}
