import AppKit
import EditorCore
import EditorKit
import UniformTypeIdentifiers

/// The films opened lately, where macOS looks for them: File › Open Recent
/// and the Dock icon's menu, which works while the app is closed.
@MainActor
struct RecentFilms {
    /// The Mac's own list, one for every copy of the app: a run with a settings folder of its own stays out of it.
    var note: (URL) -> Void = { NSDocumentController.shared.noteNewRecentDocumentURL($0) }
    var clear: () -> Void = { NSDocumentController.shared.clearRecentDocuments(nil) }
    var noted: () -> [URL] = { NSDocumentController.shared.recentDocumentURLs }

    static let none = RecentFilms(note: { _ in }, clear: {}, noted: { [] })
}

extension AppDelegate {
    private var recentPaths: [String] { runtime.editor.settings.current.recentProjects.filter { FileManager.default.fileExists(atPath: $0) } }

    /// The first start with a Dock list fills it with the films from before.
    func fillDock() {
        guard films.noted().isEmpty else { return }
        for p in recentPaths.reversed() { films.note(URL(fileURLWithPath: p)) }
    }

    /// A film came to the window. Scratch projects are not among the recent ones.
    func noteOpened(_ url: URL) {
        if runtime.editor.settings.current.recentProjects.contains(url.path) { films.note(url) }
    }

    func listRecent(in menu: NSMenu) {
        menu.removeAllItems()
        let here = window?.window?.representedURL?.path
        for p in recentPaths where p != here {
            let i = NSMenuItem(title: ((p as NSString).lastPathComponent as NSString).deletingPathExtension, action: #selector(openRecent(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = p
            i.toolTip = p
            menu.addItem(i)
        }
        if menu.items.isEmpty {
            menu.addItem(withTitle: "No Recent Projects", action: nil, keyEquivalent: "").isEnabled = false
            return
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Clear Menu", action: #selector(clearRecent(_:)), keyEquivalent: "").target = self
    }

    /// The film that is open stays remembered: the next start opens it again.
    @objc func clearRecent(_ sender: Any?) {
        let here = window?.window?.representedURL?.path
        do { try runtime.editor.settings.update { $0.recentProjects.removeAll { $0 != here } } } catch { return window.show(PlainWords.sentence(error)) }
        films.clear()
        window.showWelcome()
    }
}

/// The sheet that asks where a new film goes and what shape it has.
@MainActor
enum NewFilm {
    /// "Reel · vertical 1440 × 2560 · 60 fps · HDR", from the preset itself.
    static func words(_ name: String, _ s: ProjectSettings) -> String {
        let shape = s.width == s.height ? "square" : s.width < s.height ? "vertical" : "wide"
        return "\(SettingName.words(name)) · \(shape) \(s.width) × \(s.height) · \(s.frameRate.fps) fps" + (s.dynamicRange == .sdr ? "" : " · HDR")
    }

    static func shapes(_ presets: [String: ProjectSettings]) -> SoftPopUp {
        let popup = SoftPopUp(frame: .zero, pullsDown: false)
        let names = presets.keys.sorted()
        popup.fill(names, choose: "reel")
        for (item, name) in zip(popup.itemArray, names) { item.title = words(name, presets[name]!) }
        popup.setAccessibilityLabel("Shape")
        return popup
    }

    static func panel(_ shapes: SoftPopUp) -> NSSavePanel {
        let panel = NSSavePanel()
        panel.title = "New film"
        panel.message = "New film"
        panel.prompt = "Create"
        panel.nameFieldStringValue = "Untitled.bombilla"
        if let type = UTType(filenameExtension: "bombilla") { panel.allowedContentTypes = [type] }
        let row = NSStackView(views: [NSTextField(labelWithString: "Shape:"), shapes])
        row.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        panel.accessoryView = row
        return panel
    }
}
