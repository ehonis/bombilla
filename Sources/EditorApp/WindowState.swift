import AppKit
import EditorKit

/// Remembers secondary window frames and split positions inside the active
/// settings directory (`window-frames.json`), so a `BOMBILLA_HOME` run never
/// writes to the installed app's `UserDefaults` or saved state. Also configures
/// secondary windows so they can sit beside a full-screen editor.
@MainActor
enum WindowState {
    private struct Snapshot: Codable {
        var frames: [String: String] = [:]
        var splits: [String: Double] = [:]
    }

    private final class ObserverBox: NSObject {
        var tokens: [NSObjectProtocol] = []
        var focus: NSKeyValueObservation?
        var rest: Timer?
        deinit {
            for t in tokens { NotificationCenter.default.removeObserver(t) }
        }
    }

    private static var boxes: [ObjectIdentifier: ObserverBox] = [:]

    /// True when running against an isolated `BOMBILLA_HOME` directory rather
    /// than the installed app's usual settings folder.
    static func isIsolated(directory: URL) -> Bool {
        directory.standardizedFileURL != UserSettingsStore.usualDirectory.standardizedFileURL
    }

    private static func fileURL(in directory: URL) -> URL {
        directory.appendingPathComponent("window-frames.json")
    }

    private static func load(from directory: URL) -> Snapshot {
        let url = fileURL(in: directory)
        guard let data = try? Data(contentsOf: url),
              let snap = try? JSONDecoder().decode(Snapshot.self, from: data) else { return Snapshot() }
        return snap
    }

    private static func save(_ snap: Snapshot, to directory: URL) {
        let url = fileURL(in: directory)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(snap) {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Configures a secondary window so it can sit beside a full-screen editor,
    /// isolates Cocoa restoration under `BOMBILLA_HOME`, restores any saved
    /// frame (or centers on first run), and writes the next one once a move or
    /// resize has come to rest.
    static func attach(
        _ window: NSWindow,
        name: String,
        directory: URL,
        split: NSSplitView? = nil,
        defaultSplitPosition: CGFloat? = nil
    ) {
        window.collectionBehavior.insert(.fullScreenAuxiliary)
        if isIsolated(directory: directory) {
            window.isRestorable = false
        }

        let snap = load(from: directory)
        if let saved = snap.frames[name], !saved.isEmpty {
            window.setFrame(from: saved)
        } else {
            window.center()
        }

        if let split {
            let pos = snap.splits[name].map { CGFloat($0) } ?? defaultSplitPosition
            if let pos { split.setPosition(pos, ofDividerAt: 0) }
        }

        let box = ObserverBox()
        box.focus = FocusRing.observe(window)
        let write: @MainActor () -> Void = { [weak window, weak split, weak box] in
            box?.rest?.invalidate()
            guard let window else { return }
            var current = Self.load(from: directory)
            current.frames[name] = window.frameDescriptor
            if let split, let first = split.arrangedSubviews.first {
                let pos = split.isVertical ? first.frame.width : first.frame.height
                if pos > 0 { current.splits[name] = Double(pos) }
            }
            Self.save(current, to: directory)
        }
        let id = ObjectIdentifier(window)
        let moved: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated {
                let box = Self.boxes[id]
                box?.rest?.invalidate()
                box?.rest = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { _ in MainActor.assumeIsolated { write() } }
            }
        }
        let nc = NotificationCenter.default
        for notif in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            box.tokens.append(nc.addObserver(forName: notif, object: window, queue: .main, using: moved))
        }
        box.tokens.append(nc.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in MainActor.assumeIsolated { write() } })
        if let split {
            box.tokens.append(nc.addObserver(forName: NSSplitView.didResizeSubviewsNotification, object: split, queue: .main, using: moved))
        }
        boxes[id] = box
    }
}
