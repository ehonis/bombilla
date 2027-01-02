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
    private let bar = NSView()
    private let start = SoftButton(), back = SoftButton(), forward = SoftButton(), end = SoftButton(), full = SoftButton()
    private var tools: [ObjectIdentifier: (String, [String: JSONValue])] = [:]
    private var tips: [(SoftButton, String, String, JSONValue)] = []

    func refreshTooltips(_ app: AppDelegate) {
        play.toolTip = app.tooltip("Play or pause", tool: "player.toggle")
        loop.toolTip = app.tooltip("Repeat the marked range, the selected clips or everything", tool: "ui.loop")
        for (button, label, tool, args) in tips { button.toolTip = app.tooltip(label, tool: tool, args: args) }
    }

    weak var owner: MainWindowController?

    /// Under this the transport does not fit.
    static let least: CGFloat = 360
    /// What the transport takes from the height.
    static let transport: CGFloat = 56

    init() {
        super.init(Theme.stage)
        play.isBordered = false
        play.setAccessibilityLabel("Play")
        now.setAccessibilityLabel("Playhead time")
        play.target = self
        play.action = #selector(toggle)
        func setup(_ b: SoftButton, _ symbol: String, _ tip: String, _ tool: String, _ args: [String: JSONValue]) {
            b.image = Theme.symbol(symbol, 14, .semibold, tip)
            b.setAccessibilityLabel(tip)
            b.target = self
            b.action = #selector(pressed(_:))
            b.look = .bare
            b.side = 34
            tips.append((b, tip, tool, .object(args)))
            tools[ObjectIdentifier(b)] = (tool, args)
        }
        for button in [start, back, forward, end, loop, full] { button.allowsTab = true }
        loop.look = .bare
        loop.side = 34
        loop.image = Theme.symbol("repeat", 14, .semibold, "Loop")
        loop.setButtonType(.pushOnPushOff)
        loop.toolTip = "Repeat the marked range, the selected clips or everything"
        loop.target = self
        loop.action = #selector(looped)
        now.font = Theme.digits(22, .semibold)
        now.textColor = Theme.text
        length.font = Theme.digits(12)
        length.textColor = Theme.faint
        speed.font = Theme.digits(14, .semibold)
        speed.textColor = Theme.you
        speed.isHidden = true
        setup(start, "backward.end.fill", "Go to the start", "player.jump", ["to": .string("start")])
        setup(back, "chevron.backward", "Back one frame", "player.step", ["frames": .number(-1)])
        setup(forward, "chevron.forward", "Forward one frame", "player.step", ["frames": .number(1)])
        setup(end, "forward.end.fill", "Go to the end", "player.jump", ["to": .string("end")])
        setup(full, "arrow.up.left.and.arrow.down.right", "Full-screen picture", "ui.fullPicture", [:])
        for v in [now, speed, start, back, play, forward, end, loop, length, full] as [NSView] { bar.addSubview(v) }
        now.alignment = .right
        now.cell?.lineBreakMode = .byClipping
        length.alignment = .center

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
            bar.widthAnchor.constraint(equalTo: widthAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Reserve the speed slot even at 1×. Neither the time nor the
    /// previous size of the window decides which buttons are present.
    override func layout() {
        super.layout()
        layoutTransport(bar.bounds.width)
    }

    private func layoutTransport(_ width: CGFloat) {
        let mid = width / 2, wide = width >= 540, compact = width < 446
        func button(_ view: NSView, _ offset: CGFloat, _ side: CGFloat = 34) {
            view.frame = NSRect(x: mid + offset - side / 2, y: (44 - side) / 2, width: side, height: side)
        }
        button(play, 0, 42)
        button(back, compact ? -39 : -44, compact ? 30 : 34)
        button(forward, compact ? 39 : 44, compact ? 30 : 34)
        start.isHidden = !wide
        end.isHidden = !wide
        button(start, -80)
        button(end, 80)
        button(loop, wide ? 116 : 78, wide ? 34 : 30)
        button(full, min(mid - 17, wide ? 257 : compact ? 128 : 216))
        length.isHidden = compact

        // Measure the end time, not the running clock. Crossing an hour
        // must not move a label or change its type size.
        let speedWidth: CGFloat = compact ? 36 : 44
        let speedX = (wide ? start : back).frame.minX - speedWidth - 2
        let timeWidth = min(146, speedX - 8)
        let endTime = String(length.stringValue.dropFirst(3)) as NSString
        let sizes: [CGFloat] = wide ? [20, 16, 14] : compact ? [14, 12] : [16, 14]
        let size = sizes.first { endTime.size(withAttributes: [.font: Theme.digits($0, .semibold)]).width + 5 <= timeWidth } ?? 11
        if now.font?.pointSize != size { now.font = Theme.digits(size, .semibold) }
        let speedSize: CGFloat = compact ? 12 : 14
        if speed.font?.pointSize != speedSize { speed.font = Theme.digits(speedSize, .semibold) }
        let baseline = 22 - ((now.font?.capHeight ?? 12) / 2).rounded()
        func label(_ field: NSTextField, _ x: CGFloat, _ width: CGFloat) {
            field.setFrameSize(NSSize(width: width, height: field.intrinsicContentSize.height))
            field.setFrameOrigin(NSPoint(x: x, y: baseline - field.lastBaselineOffsetFromBottom))
        }
        label(now, speedX - 3 - timeWidth, timeWidth)
        label(speed, speedX, speedWidth)
        if !compact {
            let x = loop.frame.maxX + 2, room = full.frame.minX - 8 - x
            let needed = (length.stringValue as NSString).size(withAttributes: [.font: Theme.digits(12)]).width + 5
            let lengthSize: CGFloat = needed <= room ? 12 : 10
            if length.font?.pointSize != lengthSize { length.font = Theme.digits(lengthSize) }
            label(length, x, room)
        }
    }

    /// Exercise the same placement code off screen without resizing the editor.
    static func checkTransport(_ check: (String, Bool, String) -> Void) {
        let stage = Stage()
        for duration in ["00:09.00", "1:30:00.00", "12:00:00.00"] {
            var problem = ""
            for width in 360...900 {
                for rate: Float in [0, 2, -0.5] {
                    stage.show(time: rate == 0 ? "00:00.00" : duration, of: "of " + duration, rate: rate)
                    stage.layoutTransport(CGFloat(width))
                    let labels = [stage.now, stage.speed, stage.length].filter { !$0.isHidden }
                    let baseline = stage.now.frame.minY + stage.now.lastBaselineOffsetFromBottom
                    let fits = labels.allSatisfy {
                        $0.intrinsicContentSize.width <= $0.frame.width &&
                        $0.frame.minY + $0.lastBaselineOffsetFromBottom == baseline
                    }
                    let views = stage.bar.subviews.filter { !$0.isHidden }.sorted { $0.frame.minX < $1.frame.minX }
                    let clear = zip(views, views.dropFirst()).allSatisfy { $0.frame.maxX <= $1.frame.minX }
                    if !fits || !clear || stage.play.frame.midX != CGFloat(width) / 2 ||
                        (width >= 446 && stage.length.frame.maxX + 8 > stage.full.frame.minX) {
                        problem = "\(width) pt, \(rate)×, \(labels.map { ($0.frame, $0.intrinsicContentSize.width) })"
                        break
                    }
                }
                if !problem.isEmpty { break }
            }
            check("the transport fits on one line for " + duration, problem.isEmpty, problem)
        }
    }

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

    static func speedText(_ rate: Float) -> String {
        rate == 0 || rate == 1 ? "" : String(format: "%g×", rate)
    }

    func show(time: String, of duration: String, rate: Float) {
        let value = Self.speedText(rate)
        if speed.stringValue != value {
            speed.stringValue = value
            speed.isHidden = value.isEmpty
            needsLayout = true
        }
        if now.stringValue != time { now.stringValue = time }
        if length.stringValue != duration { length.stringValue = duration; needsLayout = true }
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
