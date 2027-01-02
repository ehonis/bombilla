import AppKit
import EditorCore
import EditorKit

/// Plan before its first shot. Files dropped here are the first shots, as files beside the shots are later.
final class PlanStart: NSView {
    weak var owner: MainWindowController?
    var shape: CGFloat = 1 { didSet { needsDisplay = true } }
    private(set) lazy var new = SoftButton(title: "Add shot", target: self, action: #selector(add))
    private let choices = NSStackView()
    let presets = SoftPopUp(frame: .zero, pullsDown: true)

    func update(_ templates: [UserSettings.PlanTemplate]) {
        presets.removeAllItems()
        presets.addItem(withTitle: "Start from a template")
        for template in templates where !template.name.isEmpty && !template.shots.isEmpty {
            let shots = template.shots
            let title = "\(template.name) · \(shots.count) " + (shots.count == 1 ? "shot" : "shots")
            presets.addItem(withTitle: title)
            presets.lastItem?.toolTip = shots.joined(separator: " · ")
            presets.lastItem?.representedObject = shots
        }
        presets.isHidden = presets.numberOfItems == 1
    }

    /// What a drop over it would do.
    private(set) var dropLabel = "" { didSet { if dropLabel != oldValue { needsDisplay = true } } }

    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { draggingUpdated(s) }
    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation {
        dropLabel = (owner?.project).flatMap { p in MediaPoolPanel.drop(s.draggingPasteboard, in: p)?.promise(in: p).words } ?? ""
        return dropLabel.isEmpty ? [] : .copy
    }

    override func draggingExited(_ s: NSDraggingInfo?) { dropLabel = "" }
    override func draggingEnded(_ s: NSDraggingInfo) { dropLabel = "" }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        dropLabel = ""
        return owner?.dropShots(s.draggingPasteboard, at: .init()) == true
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL, MediaPoolPanel.fileType, MediaPoolPanel.layerType])
        let title = NSTextField(labelWithString: "Start with one shot")
        title.font = Theme.heading
        title.textColor = Theme.text
        new.look = .main
        let prompt = SoftButton(title: "Copy prompt for an agent", target: self, action: #selector(copyPrompt))
        presets.target = self
        presets.action = #selector(make(_:))
        choices.orientation = .vertical
        choices.alignment = .leading
        choices.spacing = 12
        choices.setViews([title, new, presets, prompt], in: .top)
        choices.translatesAutoresizingMaskIntoConstraints = false
        addSubview(choices)
        NSLayoutConstraint.activate([
            choices.leadingAnchor.constraint(equalTo: centerXAnchor, constant: 8),
            choices.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -24),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    var cardRect: NSRect {
        let h = min(bounds.height * 0.72, 292, (bounds.width / 2 - 48) / max(shape, 0.01))
        return NSRect(x: bounds.midX - 20 - h * shape, y: bounds.midY + 24 - h / 2, width: h * shape, height: h)
    }

    override func draw(_ dirty: NSRect) {
        let r = cardRect
        let path = NSBezierPath(roundedRect: r, xRadius: Theme.cardRadius, yRadius: Theme.cardRadius)
        path.setLineDash([5, 4], count: 2, phase: 0)
        (dropLabel.isEmpty ? Theme.faint : Theme.you).setStroke()
        path.stroke()
        if !dropLabel.isEmpty {
            // In a narrow window the card is no wider than the longest of these words in one line.
            let middle = NSMutableParagraphStyle()
            middle.alignment = .center
            let text = NSAttributedString(string: dropLabel, attributes: [.font: Theme.font(12, .semibold), .foregroundColor: Theme.you, .paragraphStyle: middle])
            let room = r.insetBy(dx: 14, dy: 14), height = ceil(text.boundingRect(with: room.size, options: .usesLineFragmentOrigin).height)
            return text.draw(with: NSRect(x: room.minX, y: room.midY - height / 2, width: room.width, height: height), options: .usesLineFragmentOrigin)
        }
        if let icon = Theme.symbol("plus", 24, Theme.quiet) { icon.draw(at: NSPoint(x: r.midX - icon.size.width / 2, y: r.midY - icon.size.height / 2), from: .zero, operation: .sourceOver, fraction: 1) }
    }

    override func mouseDown(with e: NSEvent) { if cardRect.contains(convert(e.locationInWindow, from: nil)) { add() } }
    @objc private func add() { owner?.planPlace.addCard() }

    @objc private func copyPrompt() {
        guard let owner, let p = owner.project else { return }
        let target = p.planTarget.map { " Aim for \($0.seconds) seconds." } ?? ""
        let text = "Help me plan “\(p.name)” in Bombilla.\(target) Ask what happens and which shots matter. Use plan_get, then propose a storyboard with plan_add in one batch_apply. Include framing, camera, length and must-haves. Leave the cut unchanged."
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        owner.show("Prompt copied. Paste it into your agent chat.")
    }

    @objc private func make(_ sender: NSPopUpButton) {
        guard let shots = sender.selectedItem?.representedObject as? [String] else { return }
        let commands: [JSONValue] = shots.map { .object(["name": .string("plan.add"), "args": .object(["what": .string($0)])]) }
        owner?.planPanel.run("batch.apply", ["commands": .array(commands)])
    }
}
