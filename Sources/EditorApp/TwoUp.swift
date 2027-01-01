import AppKit
import AVFoundation
import EditorCore
import MediaEngine

/// Two frames side by side in place of the picture while a clip is slipped or
/// slid or a cut is moved: the two that change. On the main track each comes
/// from a composition of its clip alone, as long as its file (`soloClip`), which
/// is kept for the whole drag, so nothing is built while the mouse moves. What
/// lies over other pictures is nothing by itself: there they are frames of the
/// film with the change in it.
///
/// It is up from the first move until the clip is let go, and the one place that
/// puts it there. Any other picture, and the film when it runs, takes it away.
@MainActor
final class TwoUp {
    /// A frame of a clip, counted from where the clip starts now; no clip is
    /// the empty side of a cut.
    struct Side {
        var clip: Clip?
        /// The film instead, with the change; `at` is a time of it then.
        var film: Project?
        var at: Time = .zero
        var title: String
        var note = ""
    }

    /// As much of the film as is seen at these times, without its sound, so that it is
    /// put together while the mouse moves. The track that is worked on shows, hidden or not.
    static func film(_ p: Project, at times: [Time], track: EntityID) -> Project {
        let near = Time(seconds: 2)   // clips that go over into one another
        var p = p
        p.tracks = p.tracks.filter { $0.kind != .audio }.map { t in
            var t = t
            if t.id == track { t.hidden = false }
            t.clips = t.hidden ? [] : t.clips.filter { c in times.contains { c.start <= $0 + near && $0 <= c.end + near } }
            return t
        }
        return p
    }

    private unowned let owner: MainWindowController
    private var wanted: (Side, Side)?
    private var task: Task<Void, Never>?
    private var solos: [EntityID: (source: Time, solo: MainWindowController.Solo)] = [:]
    private var film: (of: Project, built: BuiltComposition)?

    init(_ owner: MainWindowController) { self.owner = owner }

    /// Shows these two; the newest pair wins and one is made at a time.
    func show(_ left: Side, _ right: Side) {
        // Started with the clip in the hand, the film goes on; the pair is back when it stops.
        guard !owner.runtime.player.isPlaying else { return }
        owner.previewBegins(.pair)
        wanted = (left, right)
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled, let self, let (left, right) = self.wanted {
                self.wanted = nil
                let a = await self.frame(left)
                if Task.isCancelled { return }
                let b = await self.frame(right)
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
        (task, film) = (nil, nil)
        solos = [:]
    }

    private func frame(_ s: Side) async -> CGImage? {
        let width = max(240, min(Int(owner.playerView.bounds.width * (owner.window?.backingScaleFactor ?? 2) / 2), 960))
        if let p = s.film {
            if film?.of != p {
                guard let built = try? await owner.runtime.media.composition(for: p, preview: owner.runtime.player.previewMode), !Task.isCancelled else { return nil }
                film = (p, built)
            }
            guard let b = film?.built else { return nil }
            // Past its end there is none: its last frame may be one of another clip.
            return try? await FrameCapture.timelineFrame(b, at: s.at, maxWidth: width)
        }
        guard let c = s.clip else { return nil }
        if solos[c.id]?.source != c.sourceStart {
            guard let solo = await owner.soloClip(c), !Task.isCancelled else { return nil }
            solos[c.id] = (c.sourceStart, solo)
        }
        guard let e = solos[c.id]?.solo else { return nil }
        let t = Time.min(Time.max(.zero, e.lead + s.at), e.built.duration - e.built.frameRate.frameDuration)
        return try? await FrameCapture.timelineFrame(e.built, at: t, maxWidth: width)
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
    var shown: [CGImage?] { pictures.map { $0.contents.map { $0 as! CGImage } } }
    var says: [String]? { isHidden ? nil : words.map(\.stringValue) }

    func show(_ sides: [(image: CGImage?, side: TwoUp.Side)]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, s) in sides.enumerated() {
            pictures[i].contents = s.image
            let text = NSMutableAttributedString(string: s.side.title, attributes: [.foregroundColor: Theme.text, .font: Theme.font(12, .medium)])
            if !s.side.note.isEmpty { text.append(NSAttributedString(string: "  " + s.side.note, attributes: [.foregroundColor: Theme.quiet, .font: Theme.digits(12)])) }
            // The field's own alignment does not reach a text that brings its look along.
            let line = NSMutableParagraphStyle()
            (line.alignment, line.lineBreakMode) = (.center, .byTruncatingMiddle)
            text.addAttribute(.paragraphStyle, value: line, range: NSRange(location: 0, length: text.length))
            words[i].attributedStringValue = text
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
