import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// Read the last snapshot without opening the package, taking its lock,
/// replaying a journal or running a project's code.
@MainActor
final class WelcomeFilm: NSButton, Hovering {
    private struct Snapshot: Decodable { let project: Project }
    let path: String
    private var length = ""
    private var picture: NSImage?
    var hovered = false { didSet { needsDisplay = true } }

    init(_ path: String) {
        self.path = path
        super.init(frame: .zero)
        title = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        toolTip = path
        isBordered = false
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { false }
    override func updateTrackingAreas() { super.updateTrackingAreas(); trackHover() }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }

    func load() async {
        let url = URL(fileURLWithPath: path)
        guard let project = try? await MediaReads.files.run({
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(Snapshot.self, from: Data(contentsOf: url.appendingPathComponent("project.json"))).project
        }), !Task.isCancelled else { return }
        title = project.name
        length = MainWindowController.short(project.duration.seconds)
        setAccessibilityLabel(title + ", " + length)
        needsDisplay = true
        let clips = project.tracks.filter { !$0.hidden && $0.kind != .audio }.flatMap(\.clips)
        for clip in clips {
            guard let asset = try? project.asset(clip.asset), asset.layer == nil, asset.info.video != nil,
                  project.covers(on: clip).isEmpty else { continue }
            let frame = await Task.detached(priority: .utility) {
                await PlanPictures.read(asset.here(package: url, small: true).path, asset.isImage ? nil : clip.sourceStart)
            }.value
            if Task.isCancelled { return }
            if let frame {
                picture = NSImage(cgImage: frame, size: .zero)
                needsDisplay = true
                break
            }
        }
    }

    override func draw(_ dirty: NSRect) {
        let rect = NSRect(x: 1, y: 1, width: bounds.width - 2, height: bounds.height - 52)
        let shape = NSBezierPath(roundedRect: rect, xRadius: Theme.cardRadius, yRadius: Theme.cardRadius)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        Theme.raised.setFill()
        rect.fill()
        if let picture { picture.planFrame(in: rect) }
        else if let icon = Theme.symbol("film", 28, Theme.quiet) {
            icon.draw(in: NSRect(x: rect.midX - icon.size.width / 2, y: rect.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height))
        }
        NSGraphicsContext.restoreGraphicsState()
        if hovered || isHighlighted { Theme.you.setStroke(); shape.lineWidth = 2; shape.stroke() }
        let label = NSAttributedString(string: title, attributes: [.font: Theme.font(14, .medium), .foregroundColor: Theme.text])
        label.draw(with: NSRect(x: 0, y: rect.maxY + 8, width: bounds.width, height: 18), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        (length as NSString).draw(at: NSPoint(x: 0, y: rect.maxY + 28), withAttributes: [.font: Theme.digits(12), .foregroundColor: Theme.quiet])
    }
}
