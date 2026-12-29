import Foundation

/// Where everything is kept that can be made again: rendered layers, export
/// segments, mattes, waveforms. Deleting it loses only time.
public enum Caches {
    /// `BOMBILLA_CACHES` moves it, as an export for another Mac does.
    public static let root: URL = {
        if let own = ProcessInfo.processInfo.environment["BOMBILLA_CACHES"], !own.isEmpty { return URL(fileURLWithPath: own, isDirectory: true) }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Bombilla", isDirectory: true)
    }()

    public static func folder(_ path: String) -> URL { root.appendingPathComponent(path, isDirectory: true) }
}
