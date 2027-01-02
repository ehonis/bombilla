import AppKit

/// How the window looks, in one place. The room is neutral, so it adds no color
/// to the footage. Two lights carry meaning, because two edit here: amber is
/// you (the playhead, what you picked, play, what you set, your comments), sky
/// is an agent (its clips, its comments, its Undo). Nothing else gets either.
enum Theme {
    // MARK: color

    private static func rgb(_ v: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }

    /// Between the panes, and the rail.
    static let ground = rgb(0x111111)
    /// Behind the picture.
    static let stage = rgb(0x0A0A0A)
    static let pane = rgb(0x1C1C1C)
    /// A card, a list, something over a pane.
    static let raised = rgb(0x262626)
    static let control = rgb(0x313131)
    static let sliderTrack = rgb(0x747474)
    static let cardCaption = rgb(0x929292)
    static let controlHover = rgb(0x3D3D3D)
    /// A button on a row that is lit itself, which has `control` behind it.
    static let onLit = rgb(0x4C4C4C), onLitHover = rgb(0x5A5A5A)
    static let line = rgb(0x2C2C2C)
    /// A track's empty lane.
    static let lane = rgb(0x181818)

    static let text = rgb(0xF2F2F2)
    static let quiet = rgb(0xA3A3A3)
    /// The least a text may stand out: 4.5 to 1 on a pane and on the ground. On anything lighter use `quiet`.
    static let faint = rgb(0x858585)

    static let you = rgb(0xFFB46B)
    static let agent = rgb(0x7CC8F5)
    /// Text on amber.
    static let onYou = rgb(0x231703)
    static let wrong = rgb(0xFF7A66)
    /// The one thing a place is for, and its text.
    static let main = rgb(0xF2F2F2), onMain = rgb(0x111111)

    /// What a clip is, on the timeline. Footage has no color of its own beside its pictures.
    static let footage = rgb(0x3A3A3C), layer = rgb(0x7A4257), sound = rgb(0x2C5C50)
    static let footageLight = rgb(0xE6E6E6), layerLight = rgb(0xF7BFD0), soundLight = rgb(0x8AD9BF)
    /// Under a layer's pictures.
    static let layerWell = rgb(0x221C21)

    // MARK: type

    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: size, weight: weight) }

    /// Times and values: round digits that keep their width while they change.
    static func digits(_ size: CGFloat, _ weight: NSFont.Weight = .medium) -> NSFont {
        let f = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        return f.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? f
    }

    static var body: NSFont { font(12) }
    static var small: NSFont { font(11) }
    static var heading: NSFont { font(15, .semibold) }
    /// A part of a panel, under the name of what the panel is about.
    static var section: NSFont { font(13, .semibold) }
    static var title: NSFont { font(22, .semibold) }
    /// The name at the top of a place.
    static var page: NSFont { font(26, .semibold) }

    // MARK: measures

    /// Between panes, which fill the window from edge to edge.
    static let gap: CGFloat = 2
    /// The rail at the left, and the row over a place. The window's own buttons stand where they meet.
    static let rail: CGFloat = 72, topRow: CGFloat = 52
    static let paneRadius: CGFloat = 6
    static let cardRadius: CGFloat = 10
    static let controlRadius: CGFloat = 6
    /// A panel's rows: their name, slider and value, side by side.
    static let panel: CGFloat = 340, row: CGFloat = 308, rowName: CGFloat = 92, rowSlider: CGFloat = 148, rowValue: CGFloat = 52

    static func symbol(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight = .medium, _ says: String? = nil) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: says)?.withSymbolConfiguration(.init(pointSize: size, weight: weight))
    }

    /// Symbols in a color, drawn many times a second on the timeline.
    @MainActor private static var tinted: [String: NSImage] = [:]
    @MainActor static func symbol(_ name: String, _ size: CGFloat, _ color: NSColor, _ weight: NSFont.Weight = .medium) -> NSImage? {
        let key = "\(name) \(size) \(weight.rawValue) \(color.hex ?? "")"
        if let i = tinted[key] { return i }
        guard let i = symbol(name, size, weight) else { return nil }
        let out = NSImage(size: i.size, flipped: false) { r in
            i.draw(in: r)
            color.set()
            r.fill(using: .sourceAtop)
            return true
        }
        tinted[key] = out
        return out
    }
}

/// A rounded part of the window.
class Pane: NSView {
    init(_ color: NSColor = Theme.pane) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = color.cgColor
        layer?.cornerRadius = Theme.paneRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Fills it with one view.
    func fill(_ v: NSView) { cover(v) }
}

/// Panes with the ground showing between them; the gap is the handle, and
/// takes the mouse a few points to each side of it.
final class GapSplitView: NSSplitView, NSSplitViewDelegate {
    /// The gap was dragged.
    var onMove: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        delegate = self
    }

    required init?(coder: NSCoder) { fatalError() }

    override var dividerThickness: CGFloat { Theme.gap }
    override func drawDivider(in rect: NSRect) {}

    func splitView(_ v: NSSplitView, effectiveRect r: NSRect, forDrawnRect drawn: NSRect, ofDividerAt i: Int) -> NSRect {
        isVertical ? r.insetBy(dx: -3, dy: 0) : r.insetBy(dx: 0, dy: -3)
    }

    /// The split view follows the mouse until it is let go, all within this call.
    override func mouseDown(with e: NSEvent) {
        let before = arrangedSubviews.map(\.frame)
        super.mouseDown(with: e)
        if arrangedSubviews.map(\.frame) != before { onMove?() }
    }
}

extension NSView {
    /// Fills this view with one view.
    func cover(_ v: NSView, insets i: NSEdgeInsets = .init()) {
        v.translatesAutoresizingMaskIntoConstraints = false
        addSubview(v)
        NSLayoutConstraint.activate([v.leadingAnchor.constraint(equalTo: leadingAnchor, constant: i.left), v.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -i.right),
                                     v.topAnchor.constraint(equalTo: topAnchor, constant: i.top), v.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -i.bottom)])
    }
}

extension Theme {
    /// The app's own look for a window beside the main one.
    @MainActor static func dress(_ w: NSWindow) {
        w.appearance = NSAppearance(named: .darkAqua)
        w.backgroundColor = ground
        w.titlebarAppearsTransparent = true
        w.titlebarSeparatorStyle = .none
    }

    /// A list on a pane: no stripes, room around the words.
    @MainActor static func dress(_ t: NSTableView) {
        t.usesAlternatingRowBackgroundColors = false
        t.backgroundColor = pane
        t.style = .inset
        t.gridStyleMask = []
        t.intercellSpacing = NSSize(width: 12, height: 4)
        guard let scroll = t.enclosingScrollView else { return }
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        round(scroll)
    }

    /// The corners of a pane, on what scrolls in one.
    @MainActor static func round(_ scroll: NSScrollView) {
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = paneRadius
        scroll.layer?.cornerCurve = .continuous
        scroll.layer?.masksToBounds = true
    }
}
