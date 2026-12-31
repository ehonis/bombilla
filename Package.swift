// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Bombilla",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "EditorCore", targets: ["EditorCore"]),
        // Not "Bombilla": on a case-insensitive disk that would be the same file as the command-line tool.
        .executable(name: "BombillaApp", targets: ["EditorApp"]),
        .executable(name: "bombilla", targets: ["bombilla"]),
    ],
    targets: [
        // Data model, commands and time math. Pure Swift: no media frameworks.
        .target(name: "EditorCore"),
        .testTarget(name: "EditorCoreTests", dependencies: ["EditorCore"]),

        // Command bus, journal, undo, user settings and the tool catalog.
        .target(name: "EditorKit", dependencies: ["EditorCore"]),
        .testTarget(name: "EditorKitTests", dependencies: ["EditorKit"]),

        // The person's accounts on YouTube, Instagram and TikTok, and posting to them.
        .target(name: "Posting", dependencies: ["EditorCore", "EditorKit"]),
        .testTarget(name: "PostingTests", dependencies: ["Posting", "MCPServer", "MediaEngine"]),

        // AVFoundation and Metal: probing, playback, rendering, export.
        .target(name: "MediaEngine", dependencies: ["EditorCore", "EditorKit", "Posting"]),
        .testTarget(name: "MediaEngineTests", dependencies: ["MediaEngine"], exclude: ["Fixtures"]),

        // Model Context Protocol: JSON-RPC handler, HTTP and stdio transports.
        .target(name: "MCPServer", dependencies: ["EditorKit"]),
        .testTarget(name: "MCPServerTests", dependencies: ["MCPServer", "MediaEngine"]),

        // The command line: the editor without a window.
        .executableTarget(name: "bombilla", dependencies: ["EditorKit", "MediaEngine", "MCPServer"]),

        // The app: window, player, timeline, keymap, with the MCP server inside.
        .executableTarget(name: "EditorApp", dependencies: ["EditorKit", "MediaEngine", "MCPServer", "Posting"]),
    ],
    swiftLanguageModes: [.v6]
)
