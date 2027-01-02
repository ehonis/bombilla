import AppKit
import EditorCore
import MediaEngine

/// How bright the picture on screen is, from its left edge to its right one:
/// black lies at the bottom, and at the top the most there is, which is white
/// only in a film without HDR. It reads the frames the player draws anyway, and
/// nothing while nobody sees it: folded away, or its window covered or gone.
@MainActor
final class WaveformView: NSView {
    static let height: CGFloat = 96
    private static let edge: CGFloat = 6
    private let picture = CALayer()
    /// Draws the paused frame again, for the first look at it.
    var onWant: (() -> Void)?
    private(set) var light: LightLevels?
    private(set) var watching = false
    /// The moment of the picture that stands still on screen; nil while it runs.
    var standsAt: () -> Time? = { nil }
    private var seen: [any NSObjectProtocol] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.ground.cgColor
        layer?.cornerRadius = Theme.controlRadius
        layer?.masksToBounds = true
        // Scaled up by less than two: smooth reads better than steps.
        picture.magnificationFilter = .linear
        picture.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(picture)
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
        toolTip = Self.sdrTip
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Brightness of the picture")
    }

    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { false }
    override var isOpaque: Bool { false }

    /// Black, the middle and white. The picture lies over them.
    override func draw(_ dirty: NSRect) {
        let r = bounds.insetBy(dx: 0, dy: Self.edge)
        for (part, strong) in [(0.0, true), (0.25, false), (0.5, false), (0.75, false), (1.0, true)] {
            (strong ? Theme.raised : Theme.pane).setFill()
            NSRect(x: 0, y: (r.minY + r.height * part).rounded() - (part == 1 ? 1 : 0), width: r.width, height: 1).fill()
        }
    }

    override func layout() {
        super.layout()
        picture.frame = bounds.insetBy(dx: 0, dy: Self.edge)
    }

    static let sdrTip = "How bright the picture is from left to right: black at the bottom, white at the top"
    static let hdrTip = "How bright the picture is from left to right: black at the bottom, white at three quarters of the height, and above it what only an HDR screen shows"

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for s in seen { NotificationCenter.default.removeObserver(s) }
        // Covered, minimized, ordered out, its app hidden, the screen locked: all of it is this one.
        seen = window.map { w in
            [NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.follow() }
            }]
        } ?? []
        follow()
    }
    override func viewDidHide() { super.viewDidHide(); follow() }
    override func viewDidUnhide() { super.viewDidUnhide(); follow() }

    private func follow() {
        let on = window?.isVisible == true && window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor
        guard on != watching else { return }
        watching = on
        guard on else { return ShownLight.shared.watch(nil) }
        ShownLight.shared.watch { [weak self] l in
            let image = Self.image(l)
            Task { @MainActor in self?.show(l, image) }
        }
        onWant?()
    }

    private func show(_ l: LightLevels, _ image: CGImage?) {
        guard watching else { return }
        // Of another moment than the player stands at: its composition also gives
        // the frame under the blade and the one behind the accent.
        if let t = standsAt(), abs(l.time.seconds - t.seconds) > 1.0 / 20 { return }
        if light?.isHDR != l.isHDR { toolTip = l.isHDR ? Self.hdrTip : Self.sdrTip }
        light = l
        picture.contents = image
        setAccessibilityValue(l.says)
    }

    /// The film came to rest at `t`. The player draws ahead of its clock, so
    /// the last frame read may be one that never showed.
    func rest(at t: Time, frame: Double) {
        guard watching, light.map({ abs($0.time.seconds - t.seconds) > frame / 2 }) ?? true else { return }
        onWant?()
    }

    nonisolated private static func image(_ l: LightLevels) -> CGImage? {
        let w = LightLevels.columns, h = LightLevels.levels
        var px = [UInt8](repeating: 0, count: w * h * 2)
        for y in 0..<h {
            for x in 0..<w {
                // Gray, already multiplied with its alpha.
                let a = l.amounts[(h - 1 - y) * w + x], i = (y * w + x) * 2
                px[i] = UInt8(Int(a) * 225 / 255)
                px[i + 1] = a
            }
        }
        guard let data = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 16, bytesPerRow: w * 2, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

extension LightLevels {
    /// The levels that have any of the picture, 0…1.
    var range: ClosedRange<Double>? {
        let used = (0..<Self.levels).filter { y in amounts[(y * Self.columns)..<((y + 1) * Self.columns)].contains { $0 > 0 } }
        guard let a = used.first, let b = used.last else { return nil }
        return Double(a) / Double(Self.levels - 1)...Double(b) / Double(Self.levels - 1)
    }

    /// For VoiceOver.
    var says: String { range.map { "From \(Int(($0.lowerBound * 100).rounded())) to \(Int(($0.upperBound * 100).rounded())) percent" } ?? "" }
}
