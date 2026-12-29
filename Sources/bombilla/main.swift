import EditorCore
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
//   bombilla footage [FOLDER]   what is on a card or in a folder; without one, the cards
//   bombilla export PROJECT FILE [--preset NAME] [--footage FOLDER]... [--draft] [--overwrite]
//                               exports a project, for a Mac that has the originals
//   bombilla remote             the other end of an export from another Mac; ssh starts it
//   bombilla allow PROJECT      lets the code in a project from elsewhere run on this Mac
//   bombilla info               where settings live and how to connect a client
//   bombilla tools              every tool with one line about it
//   bombilla version

let args = Array(CommandLine.arguments.dropFirst())
let command = args.first ?? "help"

/// Text from a project, safe to show at a terminal.
func printable(_ s: String) -> String { String(String.UnicodeScalarView(s.unicodeScalars.map { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format ? "?" : $0 })) }

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: "--\(name)"), i + 1 < args.count else { return nil }
    return args[i + 1]
}

let usage = "usage: bombilla mcp [--no-launch] | serve [--port N] | stdio | footage [folder] | export <project> <file> [--preset NAME] [--footage FOLDER] [--draft] [--overwrite] | allow <project> | info | tools | version"
if command == "version" { print(Editor.version); exit(0) }
if !["mcp", "serve", "stdio", "allow", "footage", "export", "remote", "info", "tools"].contains(command) {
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
// Only a person can allow code, so this asks at a terminal and no tool does it.
if command == "allow" {
    guard let path = args.dropFirst().first else { print("usage: bombilla allow <project>"); exit(2) }
    let package = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
    do {
        // Held while asking, so what is allowed is what was shown.
        let session = try await EditorSession.open(at: package), project = await session.project
        let trust = TrustStore(directory: settings.directory), code = trust.foreign(in: project, package: package)
        if code.isEmpty { try await session.close(); print("nothing to allow: all code in \(project.name) may already run on this Mac"); exit(0) }
        print("\(project.name) holds code this Mac has not run before:\n")
        let files = ProjectFiles(package: package)
        for c in code {
            print("  \(printable(c.name))\n    \(printable(c.runs))")
            for (path, stored) in c.files.sorted(by: { $0.key < $1.key }) {
                let size = (try? FileManager.default.attributesOfItem(atPath: files.url(stored).path)[.size] as? Int) ?? 0
                print("    \(printable(path)), \(size) bytes: \(printable(files.url(stored).path))")
            }
        }
        print("\nIt runs as you, with access to your files. Look at it first if you do not know who wrote it.")
        guard isatty(STDIN_FILENO) != 0 else { log("run this at a terminal to answer"); exit(1) }
        print("Type yes to let it run: ", terminator: "")
        guard readLine() == "yes" else { print("nothing changed"); exit(1) }
        try trust.allow(code.map(\.code))
        print("allowed")
        exit(0)
    } catch let e as EditorError where e.code == .locked {
        log("the project is open in the app: allow its code there, in the yellow bar")
        exit(1)
    } catch {
        log("\((error as? EditorError)?.message ?? "\(error)")")
        exit(1)
    }
}
if command == "remote" { exit(await MacServer.run(settings: settings)) }
if command == "footage" || command == "export" {
    do {
        if command == "footage" { try await HeadlessCommands.footage(args.dropFirst().first); exit(0) }
        var names: [String] = [], folders: [String] = [], i = 1
        while i < args.count {
            if ["--preset", "--footage"].contains(args[i]) { if args[i] == "--footage", i + 1 < args.count { folders.append(args[i + 1]) }; i += 2; continue }
            if !args[i].hasPrefix("--") { names.append(args[i]) }
            i += 1
        }
        guard names.count == 2 else { print(usage); exit(2) }
        let r = try await HeadlessCommands.export(names[0], to: names[1], preset: option("preset") ?? "youtube", footage: folders, draft: args.contains("--draft"),
                                                  replace: args.contains("--overwrite"), settings: settings) { log($0) }
        for w in r.warnings ?? [] { log("look at this first: \(w)") }
        print("\(r.path)  \(r.width)×\(r.height)  \(r.frames) frames in \(Int(r.totalSeconds.rounded())) s")
        exit(0)
    } catch {
        log((error as? EditorError)?.message ?? "\(error)")
        exit(1)
    }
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
