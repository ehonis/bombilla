import EditorKit
import Foundation
import MCPServer
import MediaEngine

// Bombilla without a window: the MCP server.
//
//   bombilla serve [--port N]   MCP over HTTP on 127.0.0.1 (token in the settings file)
//   bombilla mcp                MCP over standard input and output, for the open app;
//                               opens it when it is closed (--no-launch: does not)
//   bombilla stdio              the same without the app: this process is the editor
//   bombilla info               where settings live and how to connect a client
//   bombilla tools              every tool with one line about it
//   bombilla version

let args = Array(CommandLine.arguments.dropFirst())
let command = args.first ?? "help"

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: "--\(name)"), i + 1 < args.count else { return nil }
    return args[i + 1]
}

let usage = "usage: bombilla mcp [--no-launch] | serve [--port N] | stdio | info | tools | version"
if command == "version" { print(Editor.version); exit(0) }
if !["mcp", "serve", "stdio", "info", "tools"].contains(command) {
    print(usage)
    exit(command == "help" ? 0 : 2)
}

let settings: UserSettingsStore
do {
    settings = try UserSettingsStore()
} catch {
    log("cannot read settings: \(error)")
    exit(1)
}
// The bridge passes messages on; it needs no editor of its own.
if command == "mcp" {
    await Bridge(settings: settings.directory, launch: !args.contains("--no-launch")).run()
    exit(0)
}
let runtime = await MainActor.run { EditorRuntime(settings: settings) }
let editor = runtime.editor
let handler = MCPHandler(editor: editor, tools: await MainActor.run { runtime.tools })

/// Saves and closes the open project on Ctrl-C or a normal kill. A hard kill
/// skips this, and the journal recovers everything on the next open.
func closeOnSignals() {
    for sig in [SIGINT, SIGTERM] {
        signal(sig, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        src.setEventHandler {
            Task {
                try? await editor.closeProject()
                exit(0)
            }
        }
        src.resume()
        signalSources.append(src)
    }
}
nonisolated(unsafe) var signalSources: [DispatchSourceSignal] = []

switch command {
case "serve":
    let port = option("port").flatMap(Int.init) ?? settings.current.mcp.port
    let server = HTTPTransport(handler: handler, port: port, token: settings.current.mcp.token)
    do {
        try await server.start()
    } catch {
        log("cannot listen on 127.0.0.1:\(port): \(error)")
        exit(1)
    }
    closeOnSignals()
    log("MCP over HTTP at http://127.0.0.1:\(port)/mcp (token in \(settings.fileURL.path))")
    while true { try? await Task.sleep(nanoseconds: 3_600_000_000_000) }

case "stdio":
    closeOnSignals()
    await StdioTransport.run(handler)
    try? await editor.closeProject()

case "info":
    let s = settings.current
    let tool = Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? "bombilla"
    print("""
    Bombilla \(Editor.version)
    settings: \(settings.fileURL.path)
    app:      http://127.0.0.1:\(s.mcp.port)/mcp   (this Mac only)
    tools:    \(await MainActor.run { runtime.tools.count })

    Connect an agent on this Mac to the app:
      claude mcp add bombilla -- \(tool) mcp
    From another machine that can ssh here:
      claude mcp add bombilla -- ssh <this Mac> \(tool) mcp
    Without the app (no window; the agent has the project to itself):
      claude mcp add bombilla -- \(tool) stdio
    """)

case "tools":
    for t in await MainActor.run(body: { runtime.tools }).sorted(by: { $0.name < $1.name }) {
        print("\(t.name.replacingOccurrences(of: ".", with: "_"))\t\(t.summary)")
    }

default:
    break
}
