import AVFoundation
import EditorCore

/// The film on screen. An edit or a layer that is done gives the player a new item, and an
/// `AVPlayerLayer` is empty from then until that item has its first picture: 10 to 95 ms of black
/// (measured). So the last picture lies over it for that long. It is the one the layer was showing,
/// and goes through a video layer too, so it has the same colors in SDR and HLG: as the contents of a
/// plain layer an HLG picture came out a little darker.
@MainActor
public final class FilmScreen {
    /// Everything of it, for the view to place among its own.
    public let layer = CALayer()
    private let film = AVPlayerLayer()
    private var held: (layer: AVSampleBufferDisplayLayer, build: String?)?
    private var ready: NSKeyValueObservation?
    private var check: Task<Void, Never>?

    /// Whether the player has a picture here, and whether the last one of the item before lies over it.
    public var hasPicture: Bool { film.isReadyForDisplay }
    public var isHolding: Bool { held != nil }

    public init(background: CGColor) {
        film.videoGravity = .resizeAspect
        film.backgroundColor = background
        layer.addSublayer(film)
        ready = film.observe(\.isReadyForDisplay, options: [.new]) { [weak self] _, change in
            guard change.newValue == true else { return }
            if Thread.isMainThread { MainActor.assumeIsolated { self?.letGo() } } else { Task { @MainActor in self?.letGo() } }
        }
    }

    public weak var player: PlayerController? {
        didSet {
            guard player !== oldValue else { return }
            oldValue?.screens.remove(self)
            player?.screens.add(self)
            letGo()
            film.player = player?.player
        }
    }

    public var frame: CGRect = .zero {
        didSet { for l in [layer, film, held?.layer] { l?.frame = CGRect(origin: l === layer ? frame.origin : .zero, size: frame.size) } }
    }

    /// Lays the picture shown now over the player. Returns once it is there, which took no wait at all
    /// where it was measured: the old item must not be gone before.
    func hold() async {
        // The item before this one has no picture yet. What lies over it stays until then, or its
        // first picture would be taken for the next one's.
        await wait(500) { self.held == nil }
        guard held == nil, film.isReadyForDisplay else { return }
        // A picture that is only just there can take a moment to be given out (measured).
        var picture: CVPixelBuffer?
        await wait(50) { picture = film.displayedPixelBuffer(); return picture != nil }
        guard let picture, let sample = Self.sample(picture) else { return }
        let over = AVSampleBufferDisplayLayer()
        over.videoGravity = .resizeAspect
        held = (over, LateFrames.signature(of: picture))
        bare {
            over.frame = film.frame
            layer.addSublayer(over)
        }
        over.sampleBufferRenderer.enqueue(sample)
        await wait(50) { over.isReadyForDisplay }
    }

    /// The new item is in. Mostly the layer then says that it is empty, and when it has the next
    /// picture. But it can also go on showing the old item's until the new one is there, and say
    /// nothing (measured), so what it shows is looked at too. An item that fails never has one.
    func swapped() {
        check?.cancel()
        guard held != nil else { return }
        check = Task { [weak self] in
            var silent = 0
            while !Task.isCancelled, let self, let held {
                let item = film.player?.currentItem
                if item?.status == .failed { return letGo() }
                if film.isReadyForDisplay {
                    let now = film.displayedPixelBuffer().map { LateFrames.signature(of: $0) }
                    if let now, now != held.build { return letGo() }
                    // While it plays it need not give its picture out, and a smaller one is a copy
                    // without the name. Nothing stays for good: without this the layer shows what it
                    // has, which is not black.
                    if item?.status == .readyToPlay { silent += 1 }
                    if silent > (now.flatMap { $0 } == nil ? 50 : 200) { return letGo() }
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
    }

    /// Takes it away: the player has its own, or it is a picture of something else by now.
    func letGo() {
        guard let held else { return }
        self.held = nil
        check?.cancel()
        bare { held.layer.removeFromSuperlayer() }
    }

    private func wait(_ most: Int, until ok: () -> Bool) async {
        for _ in 0..<most where !ok() { try? await Task.sleep(for: .milliseconds(1)) }
    }

    private func bare(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    private static func sample(_ picture: CVPixelBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?, sample: CMSampleBuffer?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: picture, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: picture, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample, let all = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] else { return nil }
        all.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        return sample
    }
}
