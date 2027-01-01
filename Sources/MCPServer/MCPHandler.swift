import EditorCore
import EditorKit
import Foundation

/// The Model Context Protocol on top of the tool catalog: JSON-RPC 2.0 with
/// `initialize`, `ping`, `tools/list` and `tools/call`. Transports (HTTP and
/// stdio) pass raw messages in and send the replies back.
public struct MCPHandler: Sendable {
    public static let supportedVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    public let editor: Editor
    let tools: [String: Tool]
    let toolList: JSONValue
    private let clients = Clients()
    /// Told when a client says hello (nil), and when a tool it called starts (true) and ends (false).
    private let watch: (@Sendable (_ who: String?, _ busy: Bool?, _ tool: Tool?) -> Void)?

    /// `tools` defaults to the catalog; the app adds the tools that need the
    /// media engine (playback, frames).
    public init(editor: Editor, tools list: [Tool] = ToolCatalog.all, watch: (@Sendable (_ who: String?, _ busy: Bool?, _ tool: Tool?) -> Void)? = nil) {
        self.editor = editor
        self.watch = watch
        var map: [String: Tool] = [:]
        for t in list { map[Self.mcpName(t.name)] = t }
        tools = map
        toolList = .array(list.map(Self.describe))
    }

    /// Tool names use dots inside the editor (`timeline.split`). MCP clients
    /// accept only letters, digits, `_` and `-`, so dots become underscores.
    public static func mcpName(_ name: String) -> String { name.replacingOccurrences(of: ".", with: "_") }

    /// Handles one message or a batch. Returns nil when there is nothing to
    /// send back (only notifications). `client` names the connection.
    public func handle(_ data: Data, client: String = "local") async -> Data? {
        guard let message = try? JSONValue.parse(data) else {
            return try? Self.error(id: .null, code: -32700, "parse error").data()
        }
        if case .array(let batch) = message {
            var replies: [JSONValue] = []
            for m in batch { if let r = await handle(message: m, client: client) { replies.append(r) } }
            return replies.isEmpty ? nil : try? JSONValue.array(replies).data()
        }
        return try? await handle(message: message, client: client)?.data()
    }

    func handle(message m: JSONValue, client: String = "local") async -> JSONValue? {
        guard let method = m["method"]?.stringValue else {
            return Self.error(id: m["id"] ?? .null, code: -32600, "invalid request")
        }
        // A message without an id is a notification and gets no reply.
        guard let id = m["id"], id != .null else { return nil }
        let params = m["params"] ?? .object([:])
        switch method {
        case "initialize":
            await clients.named(client, params["clientInfo"]?["title"]?.stringValue ?? params["clientInfo"]?["name"]?.stringValue)
            watch?(await clients.author(client).name, nil, nil)
            let asked = params["protocolVersion"]?.stringValue ?? ""
            let version = Self.supportedVersions.contains(asked) ? asked : Self.supportedVersions[1]
            return Self.result(id: id, .object([
                "protocolVersion": .string(version),
                "capabilities": .object(["tools": .object(["listChanged": .bool(false)])]),
                "serverInfo": .object(["name": .string("bombilla"), "version": .string(Editor.version)]),
                "instructions": .string(Self.instructions),
            ]))
        case "ping":
            return Self.result(id: id, .object([:]))
        case "tools/list":
            return Self.result(id: id, .object(["tools": toolList]))
        case "tools/call":
            guard let name = params["name"]?.stringValue, let tool = tools[name] else {
                return Self.error(id: id, code: -32602, "unknown tool \(params["name"]?.stringValue ?? "")")
            }
            let who = await clients.author(client).name
            watch?(who, true, tool)
            defer { watch?(who, false, tool) }
            return Self.result(id: id, await call(tool, params["arguments"], client: client))
        default:
            return Self.error(id: id, code: -32601, "method not found: \(method)")
        }
    }

    /// A command as others see it; long arguments (imported files) are left out.
    private static func short(_ c: StoredCommand) -> JSONValue {
        guard let v = try? JSONValue(encoding: c), let size = try? JSONEncoder().encode(v).count, size <= 600 else {
            return .object(["name": .string(c.name)])
        }
        return v
    }

    /// Runs a tool as this client: its changes carry its name, and it is told
    /// what others changed since it last looked.
    private func run(_ tool: Tool, _ arguments: JSONValue?, client: String) async throws -> JSONValue {
        let session = await editor.session
        let revision = await session?.revision
        let me = EditContext(author: await clients.author(client),
                             seen: session == nil ? nil : await clients.seen(client, in: session!.instanceID))
        return try await EditContext.$current.withValue(me) {
            let news = tool.access == .read ? await session?.unseen() ?? [] : []
            var value = try await tool.call(editor, arguments: arguments)
            let now = await editor.session
            guard let now else { return value }
            if tool.access == .read, let revision, now.instanceID == session?.instanceID {
                if !news.isEmpty, case .object(var o) = value {
                    o["changedByOthers"] = .array(news.suffix(20).map { r in
                        .object(["revision": .number(Double(r.revision)), "by": .string(r.by.rawValue), "op": .string(r.op.rawValue),
                                 "commands": .array((r.commands ?? []).prefix(10).map(Self.short))])
                    })
                    value = .object(o)
                }
                await clients.saw(client, revision, in: now.instanceID)
            } else if now.instanceID != session?.instanceID {
                // A project it just made or opened.
                if let opened = value["revision"]?.intValue { await clients.saw(client, opened, in: now.instanceID) }
            } else if arguments?["ifRevision"]?.intValue != nil, let revision, let own = await now.lastChange(by: me.author, after: revision) {
                // It named the revision it edited, so it knew everything up to it.
                await clients.saw(client, own, in: now.instanceID)
            }
            return value
        }
    }

    func call(_ tool: Tool, _ arguments: JSONValue?, client: String = "local") async -> JSONValue {
        do {
            var value = try await run(tool, arguments, client: client)
            // A tool may return pictures under "images": each becomes an image
            // content block the model can see.
            var blocks: [JSONValue] = []
            if case .object(var o) = value, let images = o.removeValue(forKey: "images")?.arrayValue {
                for img in images {
                    if let data = img["data"], let mime = img["mimeType"] {
                        blocks.append(.object(["type": .string("image"), "data": data, "mimeType": mime]))
                    }
                }
                value = .object(o)
            }
            let text = (try? value.data()).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            blocks.insert(.object(["type": .string("text"), "text": .string(text)]), at: 0)
            var r: [String: JSONValue] = ["content": .array(blocks)]
            if case .object = value { r["structuredContent"] = value }
            return .object(r)
        } catch let e as EditorError {
            var detail: [String: JSONValue] = ["code": .string(e.code.rawValue), "message": .string(e.message)]
            if let p = e.parameter { detail["parameter"] = .string(p) }
            return .object([
                "isError": .bool(true),
                "content": .array([.object(["type": .string("text"), "text": .string("\(e.code.rawValue): \(e.message)")])]),
                "structuredContent": .object(["error": .object(detail)]),
            ])
        } catch {
            return .object([
                "isError": .bool(true),
                "content": .array([.object(["type": .string("text"), "text": .string("error: \(error)")])]),
            ])
        }
    }

    static func describe(_ t: Tool) -> JSONValue {
        var props: [String: JSONValue] = [:]
        for p in t.parameters {
            var s = schema(p.kind)
            if case .object(var o) = s {
                o["description"] = .string(p.kind.isSeconds ? "\(p.summary) (seconds)" : p.summary)
                s = .object(o)
            }
            props[p.name] = s
        }
        let required = t.parameters.filter(\.required).map { JSONValue.string($0.name) }
        var input: [String: JSONValue] = ["type": .string("object"), "properties": .object(props),
                                          "additionalProperties": .bool(false)]
        if !required.isEmpty { input["required"] = .array(required) }
        return .object([
            "name": .string(mcpName(t.name)),
            "title": .string(t.name),
            "description": .string(t.summary),
            "inputSchema": .object(input),
            "annotations": .object([
                "readOnlyHint": .bool(t.access == .read),
                "destructiveHint": .bool(false),
                "openWorldHint": .bool(false),
            ]),
        ])
    }

    static func schema(_ k: Parameter.Kind) -> JSONValue {
        switch k {
        case .string, .id: return .object(["type": .string("string")])
        case .number, .seconds: return .object(["type": .string("number")])
        case .integer: return .object(["type": .string("integer")])
        case .boolean: return .object(["type": .string("boolean")])
        case .oneOf(let v): return .object(["type": .string("string"), "enum": .array(v.map { .string($0) })])
        case .array(let inner): return .object(["type": .string("array"), "items": schema(inner)])
        case .object: return .object(["type": .string("object")])
        case .any: return .object([:])
        }
    }

    static func result(id: JSONValue, _ r: JSONValue) -> JSONValue {
        .object(["jsonrpc": .string("2.0"), "id": id, "result": r])
    }

    static func error(id: JSONValue, code: Int, _ message: String) -> JSONValue {
        .object(["jsonrpc": .string("2.0"), "id": id,
                 "error": .object(["code": .number(Double(code)), "message": .string(message)])])
    }

    static let instructions = """
    Bombilla: a video editor driven entirely through these tools.
    Start with agent_onboard: one call gives the rules, the tool map, the open project in brief,
    its notes (spec and progress in full) and what changed since they were written.
    Keep your own spec and progress in the project with notes_write, so the next session starts from them.
    A person has the project open and edits it too. When they say "this" or "here", ui_state shows what they
    have selected and where the playhead is. Call edit_begin with a few words at the start of each request.
    If they changed something you have not seen, your edit is refused and nothing is lost: read again, then retry.
    Times are timeline seconds snapped to the frame grid. Use batch_apply for many edits (one step, one undo).
    """
}

extension Parameter.Kind {
    var isSeconds: Bool { if case .seconds = self { true } else { false } }
}

/// What the server remembers about each connected agent.
private actor Clients {
    private struct Client { var name: String?; var project: UUID?; var seen = -1 }
    private var all: [String: Client] = [:]

    func named(_ id: String, _ name: String?) {
        var c = known(id)
        c.name = name
        all[id] = c
    }

    /// Connections are never announced as closed, so past 500 all start over:
    /// one still in use then has to look at the project again.
    private func known(_ id: String) -> Client {
        if let c = all[id] { return c }
        if all.count >= 500 { all.removeAll() }
        return Client()
    }

    func author(_ id: String) -> Author { Author(kind: .agent, name: all[id]?.name, id: "agent:" + id) }

    /// The last revision the client saw of this project; -1: nothing yet.
    func seen(_ id: String, in project: UUID) -> Int {
        guard let c = all[id], c.project == project else { return -1 }
        return c.seen
    }

    func saw(_ id: String, _ revision: Int, in project: UUID) {
        var c = known(id)
        c.seen = c.project == project ? max(c.seen, revision) : revision
        c.project = project
        all[id] = c
    }
}
