import AppKit
import AVFoundation
import ImageIO

/// What the viewer shows: a playing file, a still, or a sound's wave with the line that runs through it.
@MainActor
final class FootageScreen: NSView {
    private let film = AVPlayerLayer(), still = CALayer()
    private let wave = FootageWave()
    private let words = NSTextField(wrappingLabelWithString: "")
    var onClick: (() -> Void)?
    /// A sound has no picture, so its wave shows where it is.
    var samples: [Float]? { didSet { wave.samples = samples; wave.isHidden = samples == nil } }
    var fraction = 0.0 { didSet { if samples != nil { wave.fraction = fraction } } }
    /// Why there is nothing to see.
    var message = "" { didSet { words.stringValue = message; words.isHidden = message.isEmpty; needsLayout = true } }
    var player: AVPlayer? {
        get { film.player }
        set { film.player = newValue; film.isHidden = newValue == nil }
    }
    var picture: CGImage? { didSet { bare { still.contents = picture }; still.isHidden = picture == nil } }
    /// The film is drawn here, at the size it is shown.
    var hasFrame: Bool { film.isReadyForDisplay }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = Theme.stage.cgColor
        layer?.cornerRadius = Theme.paneRadius
        layer?.masksToBounds = true
        film.videoGravity = .resizeAspect
        still.contentsGravity = .resizeAspect
        layer?.addSublayer(film)
        layer?.addSublayer(still)
        words.font = Theme.body
        words.textColor = Theme.quiet
        words.alignment = .center
        for v in [wave, words] as [NSView] { addSubview(v) }
        clear()
    }

    required init?(coder: NSCoder) { fatalError() }

    func clear() { (player, picture, samples, message, fraction) = (nil, nil, nil, "", 0) }

    /// The pixels a still needs to be sharp here.
    var pixels: Int { max(256, Int(max(bounds.width, bounds.height) * (window?.backingScaleFactor ?? 2))) }

    nonisolated static func still(_ path: String, pixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: pixels,
        ] as CFDictionary)
    }

    private func bare(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        bare { film.frame = bounds; still.frame = bounds }
        wave.frame = bounds.insetBy(dx: 24, dy: max(0, (bounds.height - 220) / 2))
        let w = min(360, bounds.width - 32), h = words.sizeThatFits(NSSize(width: w, height: 200)).height
        words.frame = NSRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
    }

    override func mouseDown(with event: NSEvent) { onClick?() }
}

@MainActor
private final class FootageWave: NSView {
    var samples: [Float]? { didSet { needsDisplay = true } }
    var fraction = 0.0 { didSet { if fraction != oldValue { needsDisplay = true } } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirty: NSRect) {
        guard let samples, !samples.isEmpty, bounds.width > 1 else { return }
        Theme.soundLight.setFill()
        for x in stride(from: 0, to: Int(bounds.width), by: 3) {
            let h = max(2, CGFloat(pow(10, samples[x * samples.count / Int(bounds.width)] / 40)) * bounds.height * 0.9)
            NSRect(x: CGFloat(x), y: bounds.midY - h / 2, width: 2, height: h).fill()
        }
        Theme.you.setFill()
        NSRect(x: min(bounds.width - 2, (bounds.width * fraction).rounded()), y: 0, width: 2, height: bounds.height).fill()
    }
}

/// The length of the file: the part that is marked, and where it plays. It is dragged to go there.
@MainActor
final class FootageTimeBar: NSView {
    var fraction = 0.0 { didSet { if fraction != oldValue { needsDisplay = true } } }
    var range: ClosedRange<Double>? { didSet { if range != oldValue { needsDisplay = true } } }
    var onSeek: ((Double) -> Void)?
    override var isFlipped: Bool { true }

    override func draw(_ dirty: NSRect) {
        let line = NSRect(x: 0, y: bounds.midY - 3, width: bounds.width, height: 6)
        Theme.controlHover.setFill()
        NSBezierPath(roundedRect: line, xRadius: 3, yRadius: 3).fill()
        if let range {
            Theme.you.withAlphaComponent(0.55).setFill()
            NSRect(x: line.width * range.lowerBound, y: line.minY, width: max(2, line.width * (range.upperBound - range.lowerBound)), height: 6).fill()
        }
        Theme.you.setFill()
        let x = min(bounds.width - 3, max(0, bounds.width * fraction - 1.5))
        NSBezierPath(roundedRect: NSRect(x: x, y: bounds.midY - 9, width: 3, height: 18), xRadius: 1.5, yRadius: 1.5).fill()
    }

    private func seek(_ e: NSEvent) {
        guard bounds.width > 0 else { return }
        onSeek?(min(1, max(0, convert(e.locationInWindow, from: nil).x / bounds.width)))
    }

    override func mouseDown(with event: NSEvent) { seek(event) }
    override func mouseDragged(with event: NSEvent) { seek(event) }
}
