import AppKit
import EditorCore
import EditorKit

/// The film's picture with the transport under it. There is one, and the place
/// that shows the film has it: Edit, Color, or Share while it exports.
@MainActor
final class Stage: Pane {
    let player = PlayerView()
    let guide = SoftPopUp(frame: .zero, pullsDown: true)
    let loop = SoftButton()
    let play = PlayButton()
    let speed = NSTextField(labelWithString: "")
    private let now = NSTextField(labelWithString: "")
    private let length = NSTextField(labelWithString: "")
    private let bar = NSStackView()
    private var tools: [ObjectIdentifier: (String, [String: JSONValue])] = [:]
    weak var owner: MainWindowController?

    /// Under this the transport does not fit.
    static let least: CGFloat = 360
    /// What the transport takes from the height.
    static let transport: CGFloat = 56

    init() {
        super.init(Theme.stage)
        play.isBordered = false
        play.toolTip = "Play or pause (Space)"
        play.target = self
        play.action = #selector(toggle)
        func b(_ symbol: String, _ tip: String, _ tool: String, _ args: [String: JSONValue]) -> SoftButton {
            let b = SoftButton(image: Theme.symbol(symbol, 14, .semibold, tip)!, target: self, action: #selector(pressed(_:)))
            b.look = .bare
            b.side = 34
            b.toolTip = tip
            tools[ObjectIdentifier(b)] = (tool, args)
            return b
        }
        loop.look = .bare
        loop.side = 34
        loop.image = Theme.symbol("repeat", 14, .semibold, "Loop")
        loop.setButtonType(.pushOnPushOff)
        loop.toolTip = "Repeat the marked range, the selected clips or everything (⌘L)"
        loop.target = self
        loop.action = #selector(looped)
        now.font = Theme.digits(22, .semibold)
        now.textColor = Theme.text
        length.font = Theme.digits(12)
        length.textColor = Theme.faint
        speed.font = Theme.digits(14, .semibold)
        speed.textColor = Theme.you
        speed.isHidden = true
        bar.setViews([
            now, speed,
            b("backward.end.fill", "Go to the start (Home)", "player.jump", ["to": .string("start")]),
            b("chevron.backward", "Back one frame (←)", "player.step", ["frames": .number(-1)]),
            play,
            b("chevron.forward", "Forward one frame (→)", "player.step", ["frames": .number(1)]),
            b("forward.end.fill", "Go to the end (End)", "player.jump", ["to": .string("end")]),
            loop, length,
            b("arrow.up.left.and.arrow.down.right", "Full-screen picture", "ui.fullPicture", [:])], in: .leading)
        bar.spacing = 4
        bar.setCustomSpacing(8, after: now)
        for i in [2, 6] { bar.setVisibilityPriority(.init(400), for: bar.arrangedSubviews[i]) }
        bar.setCustomSpacing(10, after: bar.arrangedSubviews[3])
        bar.setCustomSpacing(10, after: play)
        bar.setCustomSpacing(10, after: loop)
        bar.setVisibilityPriority(.init(300), for: length)
        bar.setClippingResistancePriority(.init(250), for: .horizontal)

        guide.toolTip = "Show what a crop keeps. Only on screen, never in the export"
        guide.addItem(withTitle: "")
        guide.item(at: 0)?.image = Theme.symbol("crop", 13, .medium, "Crop guide")
        for g in Guide.allCases { guide.addItem(withTitle: g.title) }
        guide.target = self
        guide.action = #selector(guided)

        for v in [player, bar] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        addSubview(guide)
        player.onLayout = { [weak self] in self?.placeGuide() }
        NSLayoutConstraint.activate([
            player.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), player.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            player.topAnchor.constraint(equalTo: topAnchor, constant: 12), player.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.transport),
            bar.centerXAnchor.constraint(equalTo: centerXAnchor), bar.heightAnchor.constraint(equalToConstant: 44),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            bar.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 6), bar.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    private func placeGuide() {
        // Beside a tall picture, on a wide one: always at its top right corner.
        let s = guide.intrinsicContentSize, edge = player.frame.minX + player.pictureRect.maxX, room = bounds.width - edge
        let top = player.frame.maxY - (player.bounds.height - player.pictureRect.maxY)
        guide.frame = NSRect(x: (room > s.width + 16 ? edge + 8 : edge - s.width - 8).rounded(), y: (top - s.height - (room > s.width + 16 ? 0 : 8)).rounded(), width: s.width, height: s.height)
    }

    /// Without a film there is nothing to play or to frame.
    var hasFilm = true { didSet { arrange() } }
    /// Nothing on the picture or beside it that is not the film: where its colors are judged, and
    /// where it is looked at for the last time. A tool that needs the outline and its handles
    /// sets `handles` while it is on.
    var isBare = false { didSet { arrange() } }
    var handles = false { didSet { arrange() } }

    private func arrange() {
        bar.isHidden = !hasFilm
        // Beside a tall picture it would lie over what a tool writes there.
        guide.isHidden = !hasFilm || isBare || handles
        player.showsGuide = !isBare
        player.overlay.isHidden = isBare && !handles
    }

    func showKeys(_ bindings: [Keymap.Binding]) {
        for case let b as SoftButton in bar.arrangedSubviews where tools[ObjectIdentifier(b)]?.0 == "ui.fullPicture" {
            let key = bindings.first { $0.tool == "ui.fullPicture" }
            b.toolTip = "Full-screen picture" + (key.map { " (\(AppDelegate.glyphs($0.key)))" } ?? "")
        }
    }

    static func speedText(_ rate: Float) -> String {
        rate == 0 || rate == 1 ? "" : String(format: "%g×", rate)
    }

    func show(time: String, of duration: String, rate: Float) {
        let value = Self.speedText(rate)
        if speed.stringValue != value {
            speed.stringValue = value
            speed.isHidden = value.isEmpty
        }
        if now.stringValue != time { now.stringValue = time }
        if length.stringValue != duration { length.stringValue = duration }
    }

    func show(_ g: Guide) {
        player.guide = g
        guide.selectItem(at: Guide.allCases.firstIndex(of: g)! + 1)
        guide.contentTintColor = g == .none ? nil : Theme.you
    }

    @objc private func toggle() { Task { await owner?.runTool("player.toggle", .object([:])) } }
    @objc private func looped() { owner?.runBinding(tool: "ui.loop", args: nil) }
    @objc private func pressed(_ b: NSButton) {
        guard let (tool, args) = tools[ObjectIdentifier(b)] else { return }
        Task { await owner?.runTool(tool, .object(args)) }
    }
    @objc private func guided() {
        let i = guide.indexOfSelectedItem - 1
        if Guide.allCases.indices.contains(i) { owner?.setGuide(Guide.allCases[i]) }
    }
}
