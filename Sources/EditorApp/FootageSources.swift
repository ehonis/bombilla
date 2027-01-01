import AppKit
import EditorCore
import EditorKit
import MediaEngine

final class FootageSourceStack: NSStackView {
    override var isFlipped: Bool { true }
}

extension CardView {
    /// Discover cards without opening the first drive on somebody's desk.
    /// An unreachable Mac still has a row and a way to try again.
    func reload() {
        discovery?.cancel()
        browser.grid.lookAgain()
        guard let mainWindow else { return }
        let macs = mainWindow.runtime.editor.settings.current.macs
        sidebar()
        discovery = Task { [weak self] in
            guard let cards = try? await MediaReads.files.run({ Footage.cards() }), !Task.isCancelled, let self else { return }
            let volumes = cards.map { Source(title: $0.name, path: $0.path, symbol: $0.camera ? "sdcard" : "externaldrive") }
            found = volumes + found.filter { old in !old.volume && old.mac == nil && !volumes.contains { $0.path == old.path } }
            for name in macs.keys.sorted() {
                for path in macs[name]?.footage ?? [] {
                    found.append(Source(title: (path as NSString).lastPathComponent, path: path, mac: name, symbol: "desktopcomputer"))
                }
            }
            if !busy, waitingForCard || (place?.volume == true && !volumes.contains(where: { $0 == place })) { firstCard() }
            else if let place, listing?.isCancelled == true, !Disks.isLeaving(place.path) {
                // Finder's eject was refused, or the folder's card is gone.
                if FileManager.default.fileExists(atPath: place.path) { open(place) } else { firstCard() }
            }
            sidebar()
            for name in macs.keys.sorted() {
                guard let tool = mainWindow.runtime.tool("footage.cards") else { return }
                let result = try? await tool.call(mainWindow.runtime.editor, arguments: .object(["on": .string(name)]))
                guard !Task.isCancelled else { return }
                if let result {
                    asleep.remove(name)
                    if offlineMac == name { showProject() }
                    for c in result["cards"]?.arrayValue ?? [] {
                        guard let t = c["name"]?.stringValue, let path = c["path"]?.stringValue else { continue }
                        if !found.contains(where: { $0.mac == name && $0.path == path }) {
                            found.append(Source(title: t, path: path, mac: name, symbol: "desktopcomputer"))
                        }
                    }
                } else { asleep.insert(name) }
                sidebar()
            }
        }
    }

    func sidebar() {
        for v in sources.arrangedSubviews { sources.removeArrangedSubview(v); v.removeFromSuperview() }
        func group(_ title: String) {
            if let v = sources.arrangedSubviews.last { sources.setCustomSpacing(20, after: v) }
            let label = NSTextField(labelWithString: title)
            label.font = Theme.font(12, .medium)
            label.textColor = Theme.quiet
            sources.addArrangedSubview(label)
        }
        func row(_ title: String, _ icon: String, _ on: Bool = false, eject: Source? = nil, action: @escaping () -> Void) {
            let button = SourceButton(title: title, target: nil, action: nil)
            let symbol = NSImageView(image: Theme.symbol(icon, 14) ?? NSImage())
            symbol.contentTintColor = on ? Theme.you : Theme.text
            symbol.widthAnchor.constraint(equalToConstant: 20).isActive = true
            button.run = action
            button.target = button
            button.action = #selector(SourceButton.pressed)
            button.isBordered = false
            button.bezelStyle = .regularSquare
            button.alignment = .left
            button.font = Theme.font(13, on ? .semibold : .regular)
            button.lineBreakMode = .byTruncatingMiddle
            button.contentTintColor = on ? Theme.you : Theme.text
            button.isEnabled = !busy
            button.toolTip = title
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let bar = NSStackView(views: [symbol, button])
            bar.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 4)
            bar.wantsLayer = true
            bar.layer?.cornerRadius = 6
            if on { bar.layer?.backgroundColor = Theme.control.cgColor }
            button.setContentHuggingPriority(.defaultLow, for: .horizontal)
            if let eject {
                let b = SourceButton(image: Theme.symbol("eject", 12) ?? NSImage(), target: nil, action: nil)
                b.target = b
                b.action = #selector(SourceButton.pressed)
                b.isBordered = false
                b.isEnabled = !busy
                b.toolTip = "Eject " + title
                b.setAccessibilityLabel("Eject " + title)
                b.run = { [weak self] in self?.eject(eject) }
                bar.addArrangedSubview(b)
            }
            sources.addArrangedSubview(bar)
            bar.widthAnchor.constraint(equalTo: sources.widthAnchor).isActive = true
        }
        func source(_ p: Source) {
            row(p.title, p.symbol, place == p, eject: p.volume ? p : nil) { [weak self] in self?.open(p) }
        }
        row("This project", "film.stack", projectShown) { [weak self] in self?.showProject() }
        row("Look again", "arrow.clockwise") { [weak self] in self?.reload(); self?.mainWindow?.mediaPanel.lookAgain() }
        group("Cards and drives")
        for p in found where p.volume { source(p) }
        if !found.contains(where: \.volume) {
            row("No card", "sdcard", waitingForCard) { [weak self] in self?.firstCard() }
        }
        group("Folders")
        for p in found where !p.volume && p.mac == nil { source(p) }
        row("Choose folder…", "folder.badge.plus") { [weak self] in self?.chooseFolder() }
        group("Other Macs")
        for name in mainWindow?.runtime.editor.settings.current.macs.keys.sorted() ?? [] {
            row(name + (asleep.contains(name) ? " · asleep" : ""), "desktopcomputer", offlineMac == name) { [weak self] in self?.chooseMac(name) }
            for p in found where p.mac == name { source(p) }
        }
        row("Add a Mac…", "plus") { (NSApp.delegate as? AppDelegate)?.otherMacs(nil) }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles) = (true, false)
        panel.message = "Choose a folder of footage"
        if panel.runModal() == .OK, let u = panel.url { open(Source(title: u.lastPathComponent, path: u.path, symbol: "folder")) }
    }

    private func chooseMac(_ name: String) {
        if asleep.contains(name) { showOffline(name); return }
        let a = NSAlert(), field = NSTextField(string: "")
        a.messageText = "Folder on \(name)"
        a.informativeText = "Enter the folder path on the other Mac."
        field.frame = NSRect(x: 0, y: 0, width: 360, height: 24)
        a.accessoryView = field
        a.window.initialFirstResponder = field
        a.addButton(withTitle: "Look")
        a.addButton(withTitle: "Cancel")
        let path = a.runModal() == .alertFirstButtonReturn ? field.stringValue.trimmingCharacters(in: .whitespaces) : ""
        if !path.isEmpty { open(Source(title: (path as NSString).lastPathComponent, path: path, mac: name, symbol: "desktopcomputer")) }
    }

    private func eject(_ source: Source) {
        guard !busy, source.volume else { return }
        if place == source { showProject() }
        Task {
            do {
                try await NSWorkspace.shared.unmountAndEjectDeviceOffMain(URL(fileURLWithPath: source.path))
                reload()
                mainWindow?.show("\(source.title) can be taken out.")
            } catch { mainWindow?.show("Couldn’t eject \(source.title). Close any files on the drive and try again.") }
        }
    }
}

private final class SourceButton: NSButton {
    var run: (() -> Void)?
    @objc func pressed() { run?() }
}
