import AppKit
import AVFoundation
import EditorCore
import MediaEngine

/// Two frames side by side in place of the picture while a clip is slipped or
/// slid or a cut is moved: the two that change. Each comes from a composition
/// of its clip alone, as long as its file (`soloClip`), which is kept for the
/// whole drag, so nothing is built while the mouse moves.
@MainActor
final class TwoUp {
    /// A frame of a clip, counted from where the clip starts now; no clip is
    /// the empty side of a cut.
    struct Side {
        var clip: Clip?
        var at: Time = .zero
        var title: String
        var note = ""
    }

    private unowned let owner: MainWindowController
    private var wanted: (Side, Side)?
    private var task: Task<Void, Never>?
    private var solos: [EntityID: (source: Time, solo: MainWindowController.Solo)] = [:]

    init(_ owner: MainWindowController) { self.owner = owner }

    /// Shows these two; the newest pair wins and one is made at a time.
    func show(_ left: Side, _ right: Side) {
        if owner.runtime.player.isPlaying { owner.runtime.player.pause() }
        wanted = (left, right)
        guard task == nil else { return }
        task = Task { [weak self] in
            while let self, let (left, right) = self.wanted {
                self.wanted = nil
                let a = await self.frame(left), b = await self.frame(right)
                if Task.isCancelled { return }
                self.owner.playerView.show(pair: (a, left), (b, right))
                self.owner.previewShown = true
            }
            if !Task.isCancelled { self?.task = nil }
        }
    }

    /// Nothing more is made. What is shown stays until the preview ends.
    func stop() {
        wanted = nil
        task?.cancel()
        task = nil
        solos = [:]
    }

    private func frame(_ s: Side) async -> CGImage? {
        guard let c = s.clip else { return nil }
        if solos[c.id]?.source != c.sourceStart {
            guard let solo = await owner.soloClip(c), !Task.isCancelled else { return nil }
            solos[c.id] = (c.sourceStart, solo)
        }
        guard let e = solos[c.id]?.solo else { return nil }
        let t = Time.min(Time.max(.zero, e.lead + s.at), e.built.duration - e.built.frameRate.frameDuration)
        let width = Int(owner.playerView.bounds.width * (owner.window?.backingScaleFactor ?? 2) / 2)
        return try? await FrameCapture.timelineFrame(e.built, at: t, maxWidth: max(240, min(width, 960)))
    }
}

/// The two frames with what each is under it. Layers of their own, so HDR
/// frames look as they do in the player.
final class PairView: NSView {
    private let pictures = [CALayer(), CALayer()]
    private let words = [NSTextField(labelWithString: ""), NSTextField(labelWithString: "")]
    /// The shape of the project's picture.
    var canvas = CGSize(width: 9, height: 16) { didSet { needsLayout = true } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.stage.cgColor
        for p in pictures {
            p.contentsGravity = .resizeAspect
            p.backgroundColor = Theme.pane.cgColor
            p.cornerRadius = 6
            p.masksToBounds = true
            layer?.addSublayer(p)
        }
        for w in words {
            w.alignment = .center
            w.lineBreakMode = .byTruncatingMiddle
            addSubview(w)
        }
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The picture under it takes the clicks.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// What is written under the two frames, for the self-test; nil when they are not shown.
    var says: [String]? { isHidden ? nil : words.map(\.stringValue) }

    func show(_ sides: [(image: CGImage?, side: TwoUp.Side)]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, s) in sides.enumerated() {
            pictures[i].contents = s.image
            let text = NSMutableAttributedString(string: s.side.title, attributes: [.foregroundColor: Theme.text, .font: Theme.font(12, .medium)])
            if !s.side.note.isEmpty { text.append(NSAttributedString(string: "  " + s.side.note, attributes: [.foregroundColor: Theme.quiet, .font: Theme.digits(12)])) }
            words[i].attributedStringValue = text
            words[i].alignment = .center
            words[i].lineBreakMode = .byTruncatingMiddle
        }
        isHidden = false
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let gap: CGFloat = 12, line: CGFloat = 18
        // Both as large as they fit, close together in the middle.
        let room = CGSize(width: max(1, (bounds.width - gap * 3) / 2), height: max(1, bounds.height - gap * 2 - line - 6))
        let size = AVMakeRect(aspectRatio: canvas, insideRect: CGRect(origin: .zero, size: room)).size
        // A caption needs more width than a portrait frame has.
        let column = min(room.width, max(size.width, 190)), bottom = bounds.midY - (size.height + line + 6) / 2
        for i in 0..<2 {
            let middle = bounds.midX + (i == 0 ? -1 : 1) * (column + gap) / 2
            pictures[i].frame = NSRect(x: middle - size.width / 2, y: bottom + line + 6, width: size.width, height: size.height)
            words[i].frame = NSRect(x: middle - column / 2, y: bottom, width: column, height: line)
        }
        CATransaction.commit()
    }
}
