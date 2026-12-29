import Foundation

/// Files that ship with the app (effects, the agent guide): in the app
/// bundle, beside the command-line tool inside it (`Contents/Helpers`, also
/// through a symlink), or in the source tree when run from a build folder.
public enum AppResources {
    public static func url(_ name: String, inSourceTree source: String) -> URL? {
        var folders = [Bundle.main.resourceURL].compactMap { $0 }
        if let tool = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            folders.append(tool.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources"))
        }
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return (folders.map { $0.appendingPathComponent(name) } + [repo.appendingPathComponent(source)])
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }
}
