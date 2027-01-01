import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// Read the last snapshot without opening the package, taking its lock,
/// replaying a journal or running a project's code.
@MainActor
final class WelcomeFilm: NSButton, Hovering {
    private struct Snapshot: Decodable { let project: Project }
    private(set) var aspect: CGFloat = 1
    nonisolated static func snapshot(_ url: URL) throws -> Project {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Snapshot.self, from: Data(contentsOf: url.appendingPathComponent("project.json"))).project
    }

    // Compaction writes the snapshot before clearing the journal. Any
    // uncompacted edit, even a partial one, might hide a face.
    nonisolated static func compacted(_ url: URL) -> Bool {
        do {
            let path = url.appendingPathComponent("journal.jsonl")
            guard try path.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return false }
            let journal = try FileHandle(forReadingFrom: path)
            defer { try? journal.close() }
            return try journal.read(upToCount: 1) == nil
        } catch { return false }
    }
    let path: String
    private var length = ""
    private(set) var picture: NSImage?
    var hovered = false { didSet { needsDisplay = true } }

    init(_ path: String) {
        self.path = path
        super.init(frame: .zero)
        title = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        toolTip = path
        isBordered = false
        focusRingType = .none
    }

    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { !isHiddenOrHasHiddenAncestor }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return true }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { false }
    override func updateTrackingAreas() { super.updateTrackingAreas(); trackHover() }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }

    func load() async {
        let url = URL(fileURLWithPath: path)
        picture = nil
        guard let (safe, project) = try? await MediaReads.files.run({
            let safe = Self.compacted(url)
            return (safe, try Self.snapshot(url))
        }), !Task.isCancelled else { return }
        aspect = CGFloat(project.settings.width) / CGFloat(max(1, project.settings.height))
        superview?.needsLayout = true
        title = project.name
        length = MainWindowController.short(project.duration.seconds)
        setAccessibilityLabel(title + ", " + length)
        needsDisplay = true
        guard safe else { return }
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
        let w = min(bounds.width - 4, (bounds.height - 54) * aspect), h = w / max(0.01, aspect)
        let rect = NSRect(x: bounds.midX - w / 2, y: (bounds.height - 50 - h) / 2, width: w, height: h)
        let shape = NSBezierPath(roundedRect: rect, xRadius: Theme.cardRadius, yRadius: Theme.cardRadius)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        Theme.raised.setFill()
        rect.fill()
        if let picture {
            let scale = min(rect.width / picture.size.width, rect.height / picture.size.height)
            let width = picture.size.width * scale, height = picture.size.height * scale
            let frame = NSRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
            picture.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else if let icon = Theme.symbol("film", 28, Theme.quiet) {
            icon.draw(in: NSRect(x: rect.midX - icon.size.width / 2, y: rect.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height))
        }
        NSGraphicsContext.restoreGraphicsState()
        Accessibility.strokeControl(shape)
        if FocusRing.isFocused(self) { FocusRing.draw(on: self, in: rect.insetBy(dx: -2, dy: -2), radius: Theme.cardRadius) }
        else if hovered || isHighlighted { Theme.you.setStroke(); shape.lineWidth = 2; shape.stroke() }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = .center
        (title as NSString).draw(in: NSRect(x: 0, y: bounds.height - 42, width: bounds.width, height: 18),
                                 withAttributes: [.font: Theme.font(14, .medium), .foregroundColor: Theme.text, .paragraphStyle: style])
        (length as NSString).draw(in: NSRect(x: 0, y: bounds.height - 22, width: bounds.width, height: 18),
                                  withAttributes: [.font: Theme.digits(12), .foregroundColor: Theme.quiet, .paragraphStyle: style])
    }
}
