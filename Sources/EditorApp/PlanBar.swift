import AppKit
import EditorCore
import EditorKit

/// The cut and the plan share a scale, including when either overruns.
final class PlanBar: NSView {
    weak var owner: MainWindowController?
    let input = NSStackView()
    let target = SoftField(string: "")
    private let step = NSStepper()
    private var plan = PlanComparison()
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let name = NSTextField(labelWithString: "Target")
        name.font = Theme.body
        name.textColor = Theme.quiet
        target.setAccessibilityLabel("Film target in seconds or minutes and seconds")
        target.placeholderString = "Any"
        target.toolTip = "Enter seconds or minutes:seconds. Clear to leave it open."
        target.widthAnchor.constraint(equalToConstant: 64).isActive = true
        target.cell?.sendsActionOnEndEditing = true
        target.target = self
        target.action = #selector(setTarget)
        step.controlSize = .small
        step.maxValue = Time.maxTimelineSeconds
        step.valueWraps = false
        step.setAccessibilityLabel("Step film target")
        step.target = self
        step.action = #selector(stepTarget)
        input.setViews([name, target, step], in: .leading)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(_ c: PlanComparison) {
        plan = c
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Plan and cut lengths")
        setAccessibilityValue(c.summary)
        step.doubleValue = c.target?.seconds ?? 0
        if target.currentEditor() == nil { target.stringValue = c.target.map { Self.duration($0.seconds) } ?? "" }
        toolTip = "Each part is one shot. Stripes allow 3 s for an open length. The white line marks the cut."
        needsDisplay = true
    }

    @objc private func stepTarget() {
        target.stringValue = ControlPanel.number(step.doubleValue)
        setTarget()
    }

    @objc private func setTarget() {
        let s = target.stringValue.trimmingCharacters(in: .whitespaces)
        guard let n = Self.seconds(s), (0...Time.maxTimelineSeconds).contains(n) else {
            target.stringValue = plan.target.map { Self.duration($0.seconds) } ?? ""
            owner?.show("Enter seconds or a time like 1:30. Clear the target to leave it open.")
            return
        }
        target.stringValue = Self.duration(n)
        guard Time(seconds: n) != (plan.target ?? .zero) else { return }
        Task { await owner?.runTool("plan.target", .object(["length": .number(n)])) }
    }

    static func seconds(_ s: String) -> Double? {
        if s.isEmpty { return 0 }
        if !s.contains(":") { return ControlPanel.number(s) }
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let minutes = Int(parts[0]), minutes >= 0,
              let seconds = ControlPanel.number(String(parts[1])), (0..<60).contains(seconds) else { return nil }
        return Double(minutes) * 60 + seconds
    }

    static func duration(_ value: Double) -> String {
        let value = (value * 1000).rounded() / 1000
        guard value >= 60 else { return value == 0 ? "" : ControlPanel.number(value) }
        let minutes = Int(value / 60), seconds = value - Double(minutes * 60)
        return "\(minutes):" + (seconds < 10 ? "0" : "") + ControlPanel.number(seconds)
    }

    private var scale: CGFloat {
        bounds.width / max(0.01, plan.estimatedLength.seconds, plan.cutLength.seconds, plan.target?.seconds ?? 0)
    }

    override func mouseDown(with e: NSEvent) {
        let x = convert(e.locationInWindow, from: nil).x
        if let r = plan.rows.first(where: { $0.state != .suggested && ($0.plannedStart + $0.plannedLength).seconds * scale > x }) {
            owner?.planPanel.show(card: r.card.id)
        }
    }

    static func hatch(_ r: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        r.clip()
        let lines = NSBezierPath()
        for x in stride(from: r.minX, to: r.maxX + r.height, by: 6) {
            lines.move(to: NSPoint(x: x, y: r.minY))
            lines.line(to: NSPoint(x: x - r.height, y: r.maxY))
        }
        Theme.ground.withAlphaComponent(0.65).setStroke()
        lines.lineWidth = 2
        lines.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }

    override func draw(_ dirty: NSRect) {
        let cut = plan.cutLength.seconds, end = plan.estimatedLength.seconds
        let width = scale
        let target = plan.target?.seconds
        let at = (target ?? .infinity) * width
        let lane = NSRect(x: 0, y: 25, width: bounds.width, height: 9)
        Theme.control.setFill()
        lane.fill()
        for r in plan.rows where r.state != .suggested {
            let rect = NSRect(x: r.plannedStart.seconds * width, y: lane.minY, width: max(0.5, r.plannedLength.seconds * width - 1), height: lane.height)
            (r.card.id == owner?.planPanel.open ? Theme.you : Theme.quiet).setFill()
            rect.fill()
            if rect.maxX > at {
                Theme.wrong.setFill()
                NSRect(x: max(at, rect.minX), y: rect.minY, width: rect.maxX - max(at, rect.minX), height: rect.height).fill()
            }
            if r.card.length == nil { Self.hatch(rect) }
            if r.card.id == owner?.planPanel.open {
                Theme.you.setFill()
                NSRect(x: rect.minX, y: lane.minY - 4, width: rect.width, height: 3).fill()
            }
        }
        if let target, cut > target {
            Theme.wrong.setFill()
            NSRect(x: at, y: lane.maxY + 1, width: (cut - target) * width, height: 2).fill()
        }
        if target != nil {
            Theme.you.setFill()
            NSRect(x: min(bounds.width - 2, at), y: 21, width: 2, height: 17).fill()
        }
        Theme.text.setFill()
        NSRect(x: min(bounds.width - 2, cut * width), y: 22, width: 2, height: 15).fill()
        func duration(_ s: Double) -> String { MainWindowController.format(Time(seconds: s)).replacing(/\.00$/, with: "") }
        func over(_ s: Double) -> String { target.map { s > $0 ? "  ·  \(duration(s - $0)) over" : "" } ?? "" }
        let guess = plan.estimatedLength != plan.plannedLength
        let a = (guess ? "Estimate  " : "Planned  ") + duration(end) + (target.map { " of " + duration($0) } ?? "") + over(end)
        let b = "Cut  " + duration(cut) + over(cut)
        for (text, right, long) in [(a, false, end * width > at), (b, true, cut * width > at)] {
            let s = NSAttributedString(string: text, attributes: [.font: Theme.digits(12), .foregroundColor: long ? Theme.wrong : Theme.quiet])
            s.draw(at: NSPoint(x: right ? bounds.width - s.size().width : 0, y: 1))
        }
    }
}
