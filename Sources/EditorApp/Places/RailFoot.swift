import AppKit
import EditorKit

/// What the agent is doing, as far as this Mac can tell.
enum AgentState: Equatable {
    case none
    /// One asked for something in the last minutes: MCP has no lasting connection to look at.
    case connected(String)
    case working(String)
    /// None can connect, and why.
    case blocked(String)

    var says: String {
        switch self {
        case .none: "No agent connected"
        case .connected(let who): "\(who) is connected"
        case .working(let who): "\(who) is working"
        case .blocked(let why): why
        }
    }
}

/// Something that runs now and takes a while. The tile is there only while it runs.
struct RailJob: Equatable, Identifiable {
    var id: String
    var word: String
    /// 0…1; nil while it cannot be told.
    var part: Double?
    var message: String
    /// Where it belongs.
    var place: PlaceName, tab: String?
}

@MainActor
final class RailFoot: NSView {
    let agent = AgentItem()
    let history = SoftButton(image: Theme.symbol("clock.arrow.circlepath", 16, .regular, "History")!, target: nil, action: nil)
    let settings = SoftButton(image: Theme.symbol("gearshape", 16, .regular, "Settings")!, target: nil, action: nil)
    private let tiles = NSStackView()
    private var shown: [RailJob] = []
    var onJob: ((RailJob) -> Void)?

    init() {
        super.init(frame: .zero)
        for b in [history, settings] { b.look = .bare; b.side = 40 }
        history.toolTip = "History"
        settings.toolTip = "Settings (⌘,)"
        tiles.orientation = .vertical
        tiles.spacing = 4
        let all = NSStackView(views: [tiles, agent, history, settings])
        all.orientation = .vertical
        all.spacing = 2
        all.setCustomSpacing(8, after: tiles)
        cover(all)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ jobs: [RailJob]) {
        guard jobs != shown else { return }
        defer { shown = jobs }
        if jobs.map(\.id) == shown.map(\.id) {
            for (v, j) in zip(tiles.arrangedSubviews, jobs) { (v as? JobTile)?.job = j }
            return
        }
        tiles.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for j in jobs { tiles.addArrangedSubview(JobTile(j) { [weak self] in self?.onJob?($0) }) }
        tiles.isHidden = jobs.isEmpty
    }
}

/// "Export 62%"
final class JobTile: NSView, Hovering {
    var job: RailJob { didSet { if job != oldValue { needsDisplay = true; says() } } }
    var hovered = false { didSet { needsDisplay = true } }
    private let press: (RailJob) -> Void

    init(_ j: RailJob, _ press: @escaping (RailJob) -> Void) {
        (job, self.press) = (j, press)
        super.init(frame: .zero)
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 56), heightAnchor.constraint(equalToConstant: 44)])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        says()
    }

    required init?(coder: NSCoder) { fatalError() }

    private var percent: String { job.part.map { "\(Int($0 * 100))%" } ?? "…" }
    private func says() {
        toolTip = job.message.isEmpty ? nil : job.message.capitalizedFirst
        setAccessibilityLabel("\(job.word) \(percent)")
    }

    override var isFlipped: Bool { true }
    override func updateTrackingAreas() { super.updateTrackingAreas(); trackHover() }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }
    override func mouseDown(with e: NSEvent) { press(job) }
    override func accessibilityPerformPress() -> Bool { press(job); return true }

    override func draw(_ dirty: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: Theme.controlRadius, yRadius: Theme.controlRadius)
        (hovered ? Theme.control : Theme.raised).setFill()
        shape.fill()
        let a = NSAttributedString(string: job.word, attributes: [.font: Theme.font(10, .medium), .foregroundColor: Theme.quiet])
        let b = NSAttributedString(string: percent, attributes: [.font: Theme.digits(13, .semibold), .foregroundColor: Theme.text])
        a.draw(at: NSPoint(x: (bounds.width - a.size().width) / 2, y: 5))
        b.draw(at: NSPoint(x: (bounds.width - b.size().width) / 2, y: 18))
        guard let part = job.part else { return }
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        Theme.controlHover.setFill()
        NSRect(x: 0, y: bounds.height - 3, width: bounds.width, height: 3).fill()
        Theme.main.setFill()
        NSRect(x: 0, y: bounds.height - 3, width: bounds.width * part, height: 3).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Grey with nobody there, sky with an agent, a turning ring only while it
/// works, red when none can connect.
final class AgentItem: NSView, Hovering {
    var state = AgentState.none { didSet { if state != oldValue { changed() } } }
    var hovered = false { didSet { needsDisplay = true } }
    var press: () -> Void = {}
    private let ring = CAShapeLayer()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 40), heightAnchor.constraint(equalToConstant: 40)])
        ring.fillColor = nil
        ring.strokeColor = Theme.agent.cgColor
        ring.lineWidth = 2
        ring.lineCap = .round
        ring.isHidden = true
        layer?.addSublayer(ring)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        changed()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func changed() {
        needsDisplay = true
        toolTip = state.says
        setAccessibilityLabel("Agent: \(state.says)")
        guard case .working = state else { ring.isHidden = true; ring.removeAllAnimations(); return }
        ring.isHidden = false
        // Without motion the open ring stands still.
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, ring.animation(forKey: "turn") == nil else { return }
        let a = CABasicAnimation(keyPath: "transform.rotation.z")
        (a.fromValue, a.toValue, a.duration, a.repeatCount, a.isRemovedOnCompletion) = (0, -2 * Double.pi, 1.4, .infinity, false)
        ring.add(a, forKey: "turn")
    }

    override func layout() {
        super.layout()
        ring.frame = bounds
        ring.path = CGPath(ellipseIn: bounds.insetBy(dx: 5, dy: 5), transform: nil)
        ring.strokeEnd = 0.7
    }

    override func updateTrackingAreas() { super.updateTrackingAreas(); trackHover() }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }
    override func mouseDown(with e: NSEvent) { press() }
    override func accessibilityPerformPress() -> Bool { press(); return true }

    override func draw(_ dirty: NSRect) {
        if hovered {
            Theme.control.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: Theme.controlRadius, yRadius: Theme.controlRadius).fill()
        }
        let ink: NSColor = switch state {
        case .none: hovered ? Theme.text : Theme.quiet
        case .connected, .working: Theme.agent
        case .blocked: Theme.wrong
        }
        guard let i = Theme.symbol("sparkle", 15, ink, .medium) else { return }
        i.draw(in: NSRect(x: ((bounds.width - i.size.width) / 2).rounded(), y: ((bounds.height - i.size.height) / 2).rounded(), width: i.size.width, height: i.size.height))
    }
}
