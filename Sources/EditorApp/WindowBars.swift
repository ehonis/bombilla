import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The bar over the window while the open project holds code this Mac
/// has not been allowed to run. Only a click here (or `bombilla allow` typed
/// at a terminal) allows it; no tool can.
@MainActor
final class AllowBar: NSView {
    var onLook: (() -> Void)?
    private let text = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.raised.cgColor
        layer?.cornerRadius = Theme.paneRadius
        layer?.cornerCurve = .continuous
        text.textColor = Theme.text
        text.font = Theme.font(12, .medium)
        text.lineBreakMode = .byTruncatingTail
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let look = SoftButton(title: "Look and allow…", target: self, action: #selector(pressed))
        look.look = .main
        let row = NSStackView(views: [text, NSView(), look])
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.centerYAnchor.constraint(equalTo: centerYAnchor), heightAnchor.constraint(equalToConstant: 42),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ code: [ForeignCode]) {
        isHidden = code.isEmpty
        text.stringValue = "This project holds code that has not run on this Mac: \(code.map(\.name).joined(separator: ", ")). Nothing of it runs until you allow it."
    }

    @objc private func pressed() { onLook?() }
}

/// The versions of the edit as tabs next to the clock, and a button for
/// another one. The "…" beside them renames, removes or compares.
@MainActor
final class VersionTabs: NSStackView {
    weak var owner: MainWindowController?
    let tabs = SoftTabs()
    let add = SoftButton(), more = SoftButton()
    private var versions: [(id: EntityID, name: String)] = []
    private var current: EntityID?

    init() {
        super.init(frame: .zero)
        spacing = 4
        tabs.trackingMode = .selectOne
        tabs.target = self
        tabs.action = #selector(picked)
        tabs.toolTip = "Versions of the edit"
        tabs.isHidden = true
        add.image = Theme.symbol("plus.square.on.square", 13, .medium, "New version")
        add.look = .bare
        add.side = 28
        add.target = self
        add.action = #selector(added)
        add.toolTip = "Try something else: a new version of this edit, keeping this one"
        more.image = Theme.symbol("ellipsis", 13, .medium, "Versions")
        more.look = .bare
        more.side = 28
        more.target = self
        more.action = #selector(showMenu)
        more.toolTip = "Rename, compare or remove a version"
        more.isHidden = true
        for v in [tabs, more, add] as [NSView] { addArrangedSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(_ p: Project?) {
        let now = p?.versions.map { (id: $0.id, name: $0.name) } ?? []
        add.isEnabled = p != nil
        guard now.map(\.id) != versions.map(\.id) || now.map(\.name) != versions.map(\.name) || p?.version != current else { return }
        versions = now
        current = p?.version
        tabs.isHidden = now.isEmpty
        more.isHidden = now.isEmpty
        tabs.segmentCount = now.count
        for (i, v) in now.enumerated() {
            tabs.setLabel(v.name.count > 14 ? v.name.prefix(13) + "…" : v.name, forSegment: i)
            tabs.setToolTip(v.name, forSegment: i)
        }
        tabs.invalidateIntrinsicContentSize()
        tabs.needsDisplay = true
        tabs.selectedSegment = now.firstIndex { $0.id == current } ?? -1
    }

    @objc private func picked() {
        guard versions.indices.contains(tabs.selectedSegment) else { return }
        run("version.switch", ["id": .string(versions[tabs.selectedSegment].id.raw)])
    }

    @objc private func added() { run("version.add", [:]) }

    private func run(_ tool: String, _ args: [String: JSONValue]) { Task { await owner?.runTool(tool, .object(args)) } }

    @objc private func showMenu() { versionsMenu()?.popUp(positioning: nil, at: NSPoint(x: 0, y: more.bounds.height + 4), in: more) }
    override func menu(for e: NSEvent) -> NSMenu? { versionsMenu() }

    private func versionsMenu() -> NSMenu? {
        guard !versions.isEmpty else { return nil }
        let m = NSMenu()
        for v in versions {
            let i = NSMenuItem(title: "Rename \(v.name)…", action: #selector(rename(_:)), keyEquivalent: "")
            i.representedObject = v.id
            i.target = self
            m.addItem(i)
        }
        m.addItem(.separator())
        for v in versions where v.id != current {
            let i = NSMenuItem(title: "Remove \(v.name)", action: #selector(remove(_:)), keyEquivalent: "")
            i.representedObject = v.id
            i.target = self
            m.addItem(i)
        }
        m.addItem(.separator())
        let i = NSMenuItem(title: "Compare at the Playhead", action: #selector(compare), keyEquivalent: "")
        i.target = self
        m.addItem(i)
        return m
    }

    @objc private func rename(_ i: NSMenuItem) {
        guard let id = i.representedObject as? EntityID, let name = versions.first(where: { $0.id == id })?.name,
              let new = Ask.text("Rename version", name) else { return }
        run("version.rename", ["id": .string(id.raw), "name": .string(new)])
    }

    @objc private func remove(_ i: NSMenuItem) {
        if let id = i.representedObject as? EntityID { run("version.remove", ["id": .string(id.raw)]) }
    }

    @objc private func compare() { Task { await owner?.compareVersions() } }
}

/// One line of text asked in an alert.
@MainActor
enum Ask {
    static func text(_ question: String, _ value: String) -> String? {
        let a = NSAlert()
        a.messageText = question
        let f = NSTextField(string: value)
        f.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        a.accessoryView = f
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = f
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let s = f.stringValue.trimmingCharacters(in: .whitespaces)
        return s.isEmpty || s == value ? nil : s
    }
}

/// What a crop of the picture keeps, drawn over the player only: for example
/// the 3:4 a profile grid shows of a 9:16 reel.
enum Guide: String, CaseIterable {
    case none, grid = "3:4", post = "4:5", square = "1:1"

    var title: String {
        switch self {
        case .none: "No guide"
        case .grid: "3:4 profile grid"
        case .post: "4:5 post"
        case .square: "1:1 square"
        }
    }

    var ratio: CGFloat? {
        switch self {
        case .none: nil
        case .grid: 3.0 / 4
        case .post: 4.0 / 5
        case .square: 1
        }
    }
}

/// A picture in a window of its own.
@MainActor
final class PictureWindow: NSWindowController {
    init(_ image: NSImage, title: String) {
        let size = NSSize(width: min(1400, max(400, image.size.width)), height: min(900, max(300, image.size.height)))
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = title
        w.isReleasedWhenClosed = false
        w.appearance = NSAppearance(named: .darkAqua)
        let v = NSImageView(image: image)
        v.imageScaling = .scaleProportionallyUpOrDown
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        w.contentView = v
        w.setContentSize(size)
        w.center()
        super.init(window: w)
    }

    required init?(coder: NSCoder) { fatalError() }
}
