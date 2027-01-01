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

/// The versions of the edit as tabs next to the name, and a button for
/// another one. The "…" beside them has the versions there is no room for,
/// and renames, removes or compares.
@MainActor
final class VersionTabs: NSStackView {
    weak var owner: MainWindowController?
    let tabs = SoftTabs()
    let add = SoftButton(), more = SoftButton()
    private var versions: [(id: EntityID, name: String)] = []
    private var current: EntityID?
    /// Those that have a tab now, by their place among all of them.
    private var shown: [Int] = []
    private var renaming: Int?

    init() {
        super.init(frame: .zero)
        spacing = 4
        tabs.trackingMode = .selectOne
        tabs.target = self
        tabs.action = #selector(picked)
        tabs.toolTip = "Versions of the edit"
        tabs.isHidden = true
        tabs.tray = Theme.pane
        // Its room is worked out by the row, and it never holds the window at its size.
        tabs.setContentCompressionResistancePriority(.init(480), for: .horizontal)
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
        if renaming != nil { InlineRename.current?.cancel() }
        versions = now
        current = p?.version
        tabs.isHidden = now.isEmpty
        more.isHidden = now.isEmpty
        shown = []
        fit(.infinity)
        superview?.superview?.needsLayout = true
    }

    /// Names of versions often differ only at their end.
    private func words(_ i: Int) -> String { let n = versions[i].name; return n.count > 16 ? "\(n.prefix(9).trimmingCharacters(in: .whitespaces))…\(n.suffix(5).trimmingCharacters(in: .whitespaces))" : n }
    private var buttons: CGFloat { add.intrinsicContentSize.width + (versions.isEmpty ? 0 : more.intrinsicContentSize.width + 2 * spacing) }
    /// With every version, and with the current one alone.
    var width: CGFloat { buttons + (versions.isEmpty ? 0 : SoftTabs.width(versions.indices.map(words))) }
    var leastWidth: CGFloat { buttons + (versions.isEmpty ? 0 : SoftTabs.width([words(now)])) }
    private var now: Int { versions.firstIndex { $0.id == current } ?? 0 }

    /// The current version and as many beside it as there is room for, in their order.
    func fit(_ room: CGFloat) {
        guard !versions.isEmpty else { return }
        var some: Set<Int> = [renaming ?? now]
        for i in versions.indices where !some.contains(i) {
            guard buttons + SoftTabs.width((some.union([i])).sorted().map(words)) <= room else { break }
            some.insert(i)
        }
        guard some.sorted() != shown else { return }
        shown = some.sorted()
        tabs.segmentCount = shown.count
        for (i, v) in shown.enumerated() {
            tabs.setLabel(words(v), forSegment: i)
            tabs.setToolTip(versions[v].name, forSegment: i)
        }
        tabs.selectedSegment = shown.firstIndex(of: now) ?? -1
        tabs.invalidateIntrinsicContentSize()
        tabs.needsDisplay = true
    }

    @objc private func picked() {
        guard shown.indices.contains(tabs.selectedSegment) else { return }
        go(to: versions[shown[tabs.selectedSegment]].id)
    }

    private func go(to id: EntityID) { run("version.switch", ["id": .string(id.raw)]) }
    @objc private func chosen(_ i: NSMenuItem) { if let id = i.representedObject as? EntityID { go(to: id) } }

    @objc private func added() { run("version.add", [:]) }

    private func run(_ tool: String, _ args: [String: JSONValue]) { Task { await owner?.runTool(tool, .object(args)) } }

    @objc private func showMenu() { versionsMenu()?.popUp(positioning: nil, at: NSPoint(x: 0, y: more.bounds.height + 4), in: more) }
    override func menu(for e: NSEvent) -> NSMenu? { versionsMenu() }

    private func versionsMenu() -> NSMenu? {
        guard !versions.isEmpty else { return nil }
        let m = NSMenu()
        if shown.count < versions.count {
            for v in versions {
                let i = NSMenuItem(title: v.name, action: #selector(chosen(_:)), keyEquivalent: "")
                (i.representedObject, i.target, i.state) = (v.id, self, v.id == current ? .on : .off)
                m.addItem(i)
            }
            m.addItem(.separator())
        }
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
        guard let id = i.representedObject as? EntityID,
              let idx = versions.firstIndex(where: { $0.id == id }) else { return }
        let name = versions[idx].name
        renaming = idx
        fit(bounds.width)
        InlineRename.begin(in: tabs, place: { [weak self] in
            guard let self, let i = versions.firstIndex(where: { $0.id == id }), let now = shown.firstIndex(of: i), tabs.places.indices.contains(now) else { return nil }
            return tabs.places[now]
        }, value: name, onType: { [weak self] typed in
            guard let self else { return }
            if InlineRename.current == nil {
                renaming = nil
                shown = []
                fit(bounds.width)
            } else if let i = versions.firstIndex(where: { $0.id == id }), let slot = shown.firstIndex(of: i) {
                tabs.setLabel(String(typed.prefix(16)), forSegment: slot)
                tabs.invalidateIntrinsicContentSize()
            }
            superview?.layoutSubtreeIfNeeded()
        }) { [weak self] new in
            self?.run("version.rename", ["id": .string(id.raw), "name": .string(new)])
        }
    }

    @objc private func remove(_ i: NSMenuItem) {
        if let id = i.representedObject as? EntityID { run("version.remove", ["id": .string(id.raw)]) }
    }

    @objc private func compare() { Task { await owner?.compareVersions() } }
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
