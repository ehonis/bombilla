import AppKit

/// How the window looks, in one place. The footage is the light in the room:
/// everything around it is warm and dark. Two colors carry meaning, because
/// two edit here: amber is you (the playhead, play, what you set, your
/// comments), sky is an agent (its clips, its comments, its Undo).
enum Theme {
    // MARK: color

    private static func rgb(_ v: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }

    /// Between the panes.
    static let ground = rgb(0x121110)
    /// Behind the picture.
    static let stage = rgb(0x0B0A0A)
    static let pane = rgb(0x1C1A19)
    /// A track's lane, a card, a list.
    static let raised = rgb(0x262321)
    static let control = rgb(0x322E2B)
    static let controlHover = rgb(0x3F3A36)
    static let line = rgb(0x2D2A27)

    static let text = rgb(0xF4F0EA)
    static let quiet = rgb(0xABA49B)
    static let faint = rgb(0x7D766E)

    static let you = rgb(0xFFB547)
    static let agent = rgb(0x7CC8F5)
    /// Text on amber.
    static let onYou = rgb(0x231703)
    static let wrong = rgb(0xFF7A66)

    /// What a clip is, on the timeline.
    static let footage = rgb(0x3D5468), layer = rgb(0x7A4257), sound = rgb(0x2C5C50)
    static let footageLight = rgb(0xA9C9E2), layerLight = rgb(0xF2B3C6), soundLight = rgb(0x8AD9BF)

    // MARK: type

    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: size, weight: weight) }

    /// Times and values: round digits that keep their width while they change.
    static func digits(_ size: CGFloat, _ weight: NSFont.Weight = .medium) -> NSFont {
        let f = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        return f.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? f
    }

    static var body: NSFont { font(12) }
    static var small: NSFont { font(11) }
    static var heading: NSFont { font(13, .semibold) }

    // MARK: measures

    static let gap: CGFloat = 8
    static let paneRadius: CGFloat = 12
    static let controlRadius: CGFloat = 7
    /// A panel's rows: their name, slider and value, side by side.
    static let panel: CGFloat = 372, row: CGFloat = 340, rowName: CGFloat = 96, rowSlider: CGFloat = 176, rowValue: CGFloat = 52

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
    func fill(_ v: NSView) {
        v.translatesAutoresizingMaskIntoConstraints = false
        addSubview(v)
        NSLayoutConstraint.activate([v.leadingAnchor.constraint(equalTo: leadingAnchor), v.trailingAnchor.constraint(equalTo: trailingAnchor),
                                     v.topAnchor.constraint(equalTo: topAnchor), v.bottomAnchor.constraint(equalTo: bottomAnchor)])
    }
}

/// Panes with the ground showing between them; the gap is the handle.
final class GapSplitView: NSSplitView {
    override var dividerThickness: CGFloat { Theme.gap }
    override func drawDivider(in rect: NSRect) {}
}

extension Theme {
    /// The app's own look for a window beside the main one.
    @MainActor static func dress(_ w: NSWindow) {
        w.appearance = NSAppearance(named: .darkAqua)
        w.backgroundColor = ground
        w.titlebarAppearsTransparent = true
        w.titlebarSeparatorStyle = .none
    }

    /// A list on a pane: no stripes, room around the words, amber for what is picked.
    @MainActor static func dress(_ t: NSTableView) {
        t.usesAlternatingRowBackgroundColors = false
        t.backgroundColor = pane
        t.style = .inset
        t.gridStyleMask = []
        t.intercellSpacing = NSSize(width: 12, height: 4)
        guard let scroll = t.enclosingScrollView else { return }
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = paneRadius
        scroll.layer?.cornerCurve = .continuous
        scroll.layer?.masksToBounds = true
    }
}
