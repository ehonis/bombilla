import AppKit

/// The five places of the window, in the order a film is made. `rawValue` is
/// what tools call them.
enum PlaceName: String, CaseIterable, Codable {
    case plan, footage, edit, color, share

    var title: String { rawValue.capitalizedFirst }

    var symbol: String {
        switch self {
        case .plan: "checklist"
        case .footage: "sdcard"
        case .edit: "timeline.selection"
        case .color: "camera.filters"
        case .share: "paperplane"
        }
    }
}

/// One of the places the rail leads to. The window shows one at a time and
/// gives it everything right of the rail and under the top row.
///
/// The project, the playhead, the selection and the marked range belong to
/// the window, so they are the same everywhere. A place only shows them.
@MainActor
protocol Place: AnyObject {
    var name: PlaceName { get }
    /// Made once. It is out of the window while another place is shown.
    var view: NSView { get }
    /// What belongs to this place at the right of the top row, the most important last.
    var actions: [NSView] { get }
    /// Parts of the place that can be named, for tools and for the next launch. None: empty.
    var tabs: [String] { get }
    /// The part in front. Setting one that does not exist changes nothing.
    var tab: String { get set }
    /// Whether the film can be seen now. Going to a place without it stops playback.
    var showsPicture: Bool { get }
    /// Whether there is nothing to do here before a project is open.
    var needsProject: Bool { get }

    /// Just before the view is put in the window.
    func willShow()
    /// Just after it was taken out.
    func didHide()
    /// The project is another one or changed. Also called while the place is not shown.
    func update()
    /// It is in the window and has its size, or another one.
    func resized()
}

extension Place {
    var actions: [NSView] { [] }
    var tabs: [String] { [] }
    var tab: String { get { "" } set {} }
    var showsPicture: Bool { false }
    var needsProject: Bool { true }
    func willShow() {}
    func didHide() {}
    func update() {}
    func resized() {}
}

/// The top of a place that is not all picture: its name, one line of what is
/// true now, and its parts to choose from.
@MainActor
final class PageHeading: NSView {
    private let title: NSTextField
    private let line = NSTextField(labelWithString: "")
    let tabs: SoftTabs?
    var onPick: ((String) -> Void)?

    /// Numbers that are true, in one line. Empty says nothing.
    var numbers: String {
        get { line.stringValue }
        set { line.stringValue = newValue; line.toolTip = newValue }
    }

    init(_ name: String, tabs labels: [String] = []) {
        title = NSTextField(labelWithString: name)
        tabs = labels.isEmpty ? nil : SoftTabs(labels: labels, trackingMode: .selectOne, target: nil, action: nil)
        super.init(frame: .zero)
        title.font = Theme.page
        title.textColor = Theme.text
        line.font = Theme.digits(12, .regular)
        line.textColor = Theme.quiet
        line.lineBreakMode = .byTruncatingTail
        line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let words = NSStackView(views: [title, line])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 2
        let row = NSStackView(views: [words, NSView()] + (tabs.map { [$0] } ?? []))
        row.alignment = .bottom
        cover(row, insets: .init(top: 4, left: 24, bottom: 16, right: 20))
        tabs?.target = self
        tabs?.action = #selector(picked)
        setContentHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError() }

    func select(_ tab: String) {
        guard let tabs, let i = (0..<tabs.segmentCount).first(where: { tabs.label(forSegment: $0) == tab }) else { return }
        tabs.selectedSegment = i
    }

    @objc private func picked() { if let tabs { onPick?(tabs.label(forSegment: tabs.selectedSegment) ?? "") } }
}

/// A pane that shows one of several views, with tabs over them when there is more than one.
@MainActor
final class TabbedPane: Pane {
    private let parts: [(name: String, view: NSView)]
    private let choice: SoftTabs
    private let room = NSView()
    var onPick: ((String) -> Void)?

    var names: [String] { parts.map(\.name) }

    var tab: String {
        get { parts[max(0, choice.selectedSegment)].name }
        set {
            guard newValue != tab || room.subviews.isEmpty, let i = parts.firstIndex(where: { $0.name == newValue }) else { return }
            choice.selectedSegment = i
            // Views out of the window are not built again on every change.
            room.subviews.forEach { $0.removeFromSuperview() }
            room.cover(parts[i].view)
        }
    }

    init(_ parts: [(name: String, view: NSView)]) {
        self.parts = parts
        choice = SoftTabs(labels: parts.map(\.name), trackingMode: .selectOne, target: nil, action: nil)
        super.init()
        choice.target = self
        choice.action = #selector(picked)
        for v in [choice, room] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            choice.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10), choice.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            choice.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            room.leadingAnchor.constraint(equalTo: leadingAnchor), room.trailingAnchor.constraint(equalTo: trailingAnchor),
            room.topAnchor.constraint(equalTo: choice.bottomAnchor), room.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        choice.selectedSegment = 0
        room.cover(parts[0].view)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// A number beside a tab's name: comments that wait.
    func count(_ n: Int, on name: String) {
        guard let i = parts.firstIndex(where: { $0.name == name }) else { return }
        choice.setLabel(n > 0 ? "\(name) \(n)" : name, forSegment: i)
        choice.needsDisplay = true
    }

    @objc private func picked() {
        let name = parts[choice.selectedSegment].name
        room.subviews.forEach { $0.removeFromSuperview() }
        room.cover(parts[choice.selectedSegment].view)
        onPick?(name)
    }
}
