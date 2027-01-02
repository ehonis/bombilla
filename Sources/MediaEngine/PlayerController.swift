import AVFoundation
import EditorCore
import EditorKit
import Foundation

/// The one player of the open project. It follows the project: after every
/// change the composition is rebuilt and swapped in at the same playhead, so
/// what plays is always the current edit. The app shows its picture; agents
/// drive it through the `player` tools.
@MainActor
public final class PlayerController {
    public let player = AVPlayer()
    public private(set) var built: BuiltComposition?
    public private(set) var revision = -1
    public private(set) var playbackError: Error?
    public var lastError: String? { playbackError.map { String(describing: $0) } }
    /// A clip that stays silent because its sound cannot be made; the film plays.
    public private(set) var soundProblem: SoundProblem?
    /// Called on the main actor after each rebuild.
    public var onRebuild: (() -> Void)?
    /// An explicit step or jump, separate from scrubbing and playback.
    public var onNavigate: ((Time) -> Void)?
    #if DEBUG
    // A test can hold the old and new items on either side of a rebuild.
    var beforeRebuild: (@MainActor () async -> Void)?
    var afterLeadIn: (@MainActor () async -> Void)?
    var afterRebuild: (@MainActor () async -> Void)?
    var beforeSeek: (@MainActor () async -> Void)?
    var readyToSeek: (@MainActor () -> Void)?
    #endif
    /// A new run of playback, even if no window tick saw the pause.
    public var onStart: (() -> Void)?

    /// Whether the display showing the picture has HDR; nil without a window.
    /// The app keeps it current (see `refreshPreviewRange`).
    public private(set) var displayHDR: Bool?
    /// Whether the timeline being played shows HDR footage.
    private var hdrFootage = false
    /// The preview mode the last rebuild was asked for, whether it worked or not.
    private var builtMode: MediaContext.PreviewMode?

    private let media: MediaContext
    private var watcher: Task<Void, Never>?
    private var observedSession: UUID?

    public init(media: MediaContext) {
        self.media = media
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = false
    }

    /// Starts following the open project, if it is not followed already.
    public func follow() async {
        guard let session = await media.editor.session else {
            watcher?.cancel()
            watcher = nil
            let last = observedSession
            observedSession = nil
            moves.changedSession(to: nil)
            forgetSeek()
            late = nil
            (loopRate, resuming) = (0, nil)
            ahead.removeAll()
            player.replaceCurrentItem(with: nil)
            built = nil
            frameRate = .fps60
            (playbackError, soundProblem) = (nil, nil)
            revision = -1
            if let last { await media.close(last) }
            return
        }
        let id = session.instanceID
        if id == observedSession {
            // Catch up at once if an edit has not been picked up yet.
            let behind = await session.revision != revision
            guard observedSession == id else { return }
            if behind || previewMode != builtMode { await rebuild() }
            return
        }
        let last = observedSession
        observedSession = id
        // Its picture stays until the next one is there; its sounds are not made any more.
        built?.sounds = .init()
        moves.changedSession(to: id)
        (playbackError, soundProblem) = (nil, nil)
        forgetSeek()
        late = nil
        loopRate = 0
        ahead.removeAll()
        watcher?.cancel()
        if let last { await media.close(last) }
        let rate = await session.project.settings.frameRate
        guard observedSession == id else { return }
        frameRate = rate
        await rebuild()
        let changes = await session.changes()
        guard observedSession == id else { return }
        watcher = Task { [weak self] in
            for await _ in changes {
                guard self?.observedSession == id else { return }
                await self?.rebuild()
            }
        }
    }

    /// Whether an HLG project plays as SDR now: the setting and the display decide.
    public var showsSDR: Bool { media.editor.settings.current.preview.showsSDR(displayHDR: displayHDR, hdrFootage: hdrFootage) }

    /// How the player shows the project now: an HLG project may play as SDR.
    public var previewMode: MediaContext.PreviewMode {
        .init(sdr: showsSDR, small: media.editor.settings.current.footage.playPreviews, player: true)
    }

    /// The range of the picture being played.
    public var previewRange: DynamicRange? { built.map { $0.hdr && !$0.sdrPreview ? .hlg : .sdr } }

    /// Takes the display the picture is on and shows the range that applies.
    /// Cheap when nothing changed, so the app calls it on its timer: that
    /// catches a window moved to another screen, HDR switched in System
    /// Settings and a changed setting alike.
    public func refreshPreviewRange(displayHDR hdr: Bool?) {
        if let hdr { displayHDR = hdr }
        guard observedSession != nil, let last = builtMode else { return }
        let now = previewMode
        guard now != last else { return }
        builtMode = now   // once per change, also when the build fails
        Task { await rebuild() }
    }

    /// Closes every file it plays and opens those that are here now, for
    /// example when a card is about to be taken out. The playhead stays.
    public func reopen() async {
        // As when replacing an item, keep the jump the old item will cancel.
        wanted = wanted ?? restartTime ?? rawTime
        restartTime = nil
        player.replaceCurrentItem(with: nil)
        built = nil
        await media.letGo()
        await rebuild()
    }

    /// The rebuild running now; the next one waits for it.
    private var rebuildChain: Task<Void, Never>?

    /// Rebuilds the composition and keeps the playhead and the play state.
    /// Rebuilds run one after another: two at once would read the playhead
    /// of an item still seeking (0) and move it back to the start.
    public func rebuild() async { await rebuild { true } }

    /// Sound was made, or cannot be: builds again if the film lacks some, and
    /// not when an edit has brought it along already.
    public func soundsChanged() async {
        await rebuild { self.built.map { $0.sounds.pending || !$0.sounds.isWhole } ?? false }
    }

    private func rebuild(if needed: @escaping @MainActor () -> Bool) async {
        let previous = rebuildChain
        let task = Task { @MainActor in
            await previous?.value
            if needed() { await self.rebuildNow() }
        }
        rebuildChain = task
        await task.value
        #if DEBUG
        await afterRebuild?()
        #endif
    }

    private func rebuildNow() async {
        #if DEBUG
        await beforeRebuild?()
        #endif
        // Before it is built: an edit in the meantime is not in it, and a seek
        // past the old end has to wait for the next one.
        // Nothing is open: it was asked for by what was closed meanwhile.
        let followed = observedSession
        guard let session = await media.editor.session else { return }
        let from = await session.revision
        hdrFootage = await session.project.showsHDRFootage
        let mode = previewMode
        builtMode = mode
        do {
            var built: BuiltComposition, missing: BuildError?
            do { built = try await media.composition(preview: mode) } catch let e as BuildError {
                // One lost file is no reason to show nothing: the rest plays.
                guard case .missingFile = e else { throw e }
                missing = e
                var rest = mode
                rest.partial = true
                built = try await media.composition(preview: rest)
            }
            // Closed while it was built: it comes too late.
            guard observedSession == followed else { return }
            await install(built, from: from)
            guard observedSession == followed else { return }
            revision = from
            playbackError = missing
            soundProblem = built.soundProblem
        } catch is CancellationError {
            return
        } catch {
            guard observedSession == followed else { return }
            playbackError = error
            soundProblem = nil
            await settleEnd(from: from)
        }
        onRebuild?()
    }

    /// Installs a composition that may already be behind the latest edit.
    func install(_ built: BuiltComposition, from: Int) async {
        if let old = self.built, old.composition === built.composition, player.currentItem != nil {
            // The compositor already reads the new looks.
            if rate == 0 { redrawFrame() }
        } else {
            await replaceItem(with: built)
        }
        await settleEnd(from: from)
    }

    private func replaceItem(with built: BuiltComposition) async {
        // It goes on as it did, or as it is told to until then.
        resuming = isPlaying ? player.defaultRate : 0
        // A seek still on its way wins over where the old item stood:
        // replacing the item cancels it, and the owner (or an agent)
        // asked for that time last.
        let stands = rawTime
        var kept = (wanted ?? restartTime ?? stands).snapped(to: built.frameRate)
        // Playing goes on from the next frame, never from one already passed.
        if rate > 0, wanted == nil, restartTime == nil, kept < stands { kept = Time.min(kept + built.frameRate.frameDuration, Time.max(kept, duration)) }
        restartTime = nil
        wanted = kept
        let item = AVPlayerItem(asset: built.composition)
        item.videoComposition = built.videoComposition
        item.audioMix = built.audioMix
        item.audioTimePitchAlgorithm = .spectral
        settling = item
        player.replaceCurrentItem(with: item)
        self.built = built
        frameRate = built.frameRate
        late = nil
        built.late.onLate { [weak self, weak late = built.late] t in Task { @MainActor in self?.drewLate(at: t, by: late) } }
        watchLoop()
        let target = Time.min(kept, duration), ask = asks
        let landed = await exactSeek(target)
        // A newer seek, still on its way, keeps showing where it goes.
        if landed || ask == asks { settled(item) }
        if landed, ask == asks, target == kept, wanted == kept {
            wanted = nil
            await revealNavigation(at: target)
        }
        redrawLate()
        let goesOn = isPlaying
        resuming = nil
        // Paused meanwhile, as by another sound, it stays so.
        if goesOn, loopRate != 0 { player.play() }
    }

    /// Even a failed build can make the installed item's end final.
    /// During reopen there is no item yet, so keep the playhead for the retry.
    private func settleEnd(from revision: Int) async {
        guard let kept = wanted, kept > duration else { return }
        let ask = asks
        if let latest = await media.editor.session?.revision, latest > revision { return }
        guard built != nil, ask == asks, wanted == kept else { return }
        wanted = moves.decoding ? duration : nil
        await revealNavigation(at: duration)
        redrawLate()
    }

    /// Draws the paused frame again (after its looks changed): a new copy of
    /// the same video composition makes the player ask the compositor again.
    public func redrawFrame() {
        guard let item = player.currentItem, let vc = built?.videoComposition else { return }
        item.videoComposition = vc.mutableCopy() as? AVVideoComposition
        // A new item still settling on its frame (just rebuilt) may skip the
        // new composition; a seek to the same frame makes it draw for sure.
        if item.status != .readyToPlay || wanted != nil { return }
        player.seek(to: player.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// The frame whose last picture was drawn from another moment's frame
    /// (see `LateFrames`), until it is drawn again.
    private var late: Time?
    // Playback draws ahead of its clock. Keep a bounded history of late
    // notices for this run, including ones for frames not on screen yet.
    private var ahead: [Time] = []
    private weak var drawing: LateFrames?

    private func drewLate(at t: Time, by composition: LateFrames?) {
        // A notice can come after its composition was replaced, and frame
        // captures draw with this one, anywhere.
        guard let composition, composition === built?.late else { return }
        if isPlaying {
            if drawing !== composition { ahead.removeAll(); drawing = composition }
            if ahead.count == 32 { ahead.removeFirst() }
            ahead.append(t)
            return
        }
        guard isFrame(t, at: currentTime) else { return }
        late = t
        redrawLate()
    }

    /// Draws the paused frame again when its picture shows another moment's
    /// frame. If the new picture is late too it comes back here, until it is
    /// right or `LateFrames` takes it as it is. A seek on its way is left
    /// alone: it asks here once it has landed. Where the app lays an exact
    /// still over there is no need.
    private func redrawLate() {
        guard rate == 0, wanted == nil, let t = late, isFrame(t, at: rawTime),
              let built, built.inOrderStart(at: t) == nil, built.prerolled(at: t) == nil else { return }
        late = nil
        redrawFrame()
    }

    /// Whether the frame drawn for `t` is the one on screen at `playhead`.
    private func isFrame(_ t: Time, at playhead: Time) -> Bool {
        t <= playhead && playhead < t + (built?.frameRate ?? .fps60).frameDuration
    }

    /// Shows looks and covers that are not applied yet (a slider or a box being dragged)
    /// on the current frame, without touching the project.
    public func previewLive(_ p: Project) {
        guard let built else { return }
        built.setLive(p)
        if rate == 0 { redrawFrame() }
    }

    /// The playhead: where a seek or a rebuild still on its way is going,
    /// else where the player stands. While an item is being replaced the
    /// player itself reads 0 for a moment, playing or not; the playhead never
    /// jumps there.
    public var currentTime: Time { rate == 0 || settling != nil ? wanted ?? restartTime ?? rawTime : rawTime }

    /// A new item until a seek has landed on it.
    private var settling: AVPlayerItem?
    private func settled(_ item: AVPlayerItem?) { if item === settling { settling = nil } }

    /// Where the player's current item actually stands.
    private var rawTime: Time { time(player.currentTime()) }

    /// Frames the display skipped since the current item started, as the
    /// player reports them. Only meaningful while a window shows the picture.
    public var droppedFrames: Int {
        player.currentItem?.accessLog()?.events.reduce(0) { $0 + max(0, $1.numberOfDroppedVideoFrames) } ?? 0
    }
    public var isPlaying: Bool { rate != 0 }

    /// How fast it plays, backward below zero. While an item is being replaced
    /// the player may stand still for a moment; what it goes on with counts.
    public var rate: Float {
        if let resuming { return resuming }
        guard let told else { return player.rate }
        // AVPlayer stops by itself at the end, but it never starts by itself.
        return told.rate == 0 || told.at.duration(to: .now) < .milliseconds(50) ? told.rate : player.rate
    }
    /// The last thing it was told. AVPlayer on macOS 26 can give the rate from
    /// before that again, for up to 5 ms (measured): a new item in that
    /// moment would start a paused film, or stop one just started.
    private var told: (rate: Float, at: ContinuousClock.Instant)?
    /// What it goes on with, while an item is being replaced.
    private var resuming: Float?
    public var duration: Time { built?.duration ?? .zero }

    /// The stretch playback repeats; nil plays to the end and stops.
    public private(set) var loop: TimeRange?
    private var loopWatch: [Any] = []

    /// Repeats a stretch of the timeline from now on (nil: no more).
    public func setLoop(_ range: TimeRange?) {
        loop = range
        watchLoop()
        onRebuild?()
    }

    /// Goes back to the start whenever the end of the loop is reached. Asked
    /// again for every new player item.
    private func watchLoop() {
        for w in loopWatch { player.removeTimeObserver(w) }
        loopWatch = []
        NotificationCenter.default.removeObserver(self, name: AVPlayerItem.didPlayToEndTimeNotification, object: nil)
        // What it repeated was cut away.
        if let l = loop, duration.ticks > 0, l.start >= duration { loop = nil }
        guard let loop else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(playedToEnd(_:)), name: AVPlayerItem.didPlayToEndTimeNotification, object: nil)
        for edge in [loop.start, loop.end] where edge > .zero && edge < duration {
            let reverse = edge == loop.start
            loopWatch.append(player.addBoundaryTimeObserver(forTimes: [NSValue(time: cm(edge))], queue: .main) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isPlaying, (self.rate < 0) == reverse else { return }
                    self.again()
                }
            })
        }
    }

    /// A held key may stop only the play request it started.
    public private(set) var playRequest = 0
    private var loopRate: Float = 0

    @objc private func playedToEnd(_ n: Notification) {
        if n.object as? AVPlayerItem === player.currentItem { again() }
    }

    private func again() {
        guard let loop, loopRate != 0 else { return }
        restart(loop, at: loopRate)
        told = (loopRate, .now)
        player.rate = loopRate
    }

    /// Replacing the item can cancel a jump before the player reports its new time.
    private var restartTime: Time?

    private func restart(_ range: TimeRange, at rate: Float) {
        let end = Time.min(range.end, duration)
        let t = rate < 0 ? end : Time.min(range.start, end)
        forgetSeek()
        restartTime = t
        let item = player.currentItem
        player.seek(to: cm(t), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, asks, weak item] landed in
            Task { @MainActor in
                if landed { self?.settled(item) }
                if self?.asks == asks { self?.restartTime = nil }
            }
        }
    }

    public func play(rate: Float = 1) {
        guard rate.isFinite, rate != 0 else { return pause() }
        moves.navigation = nil
        let range = loop ?? TimeRange(start: .zero, duration: duration)
        let t = currentTime, end = Time.min(range.end, duration)
        if rate < 0 ? t <= range.start || t > end : t < range.start || t >= end {
            restart(range, at: rate)
        }
        if !isPlaying {
            ahead.removeAll()
            onStart?()
        }
        playRequest += 1
        loopRate = rate
        told = (rate, .now)
        // A rebuild resumes with AVPlayer.play(), which uses defaultRate.
        player.defaultRate = rate
        if resuming != nil { resuming = rate }
        player.isMuted = rate != 1 && rate != 2
        player.rate = rate
    }

    public func pause() {
        let reverse = rate < 0
        loopRate = 0
        told = (0, .now)
        if resuming != nil { resuming = 0 }
        player.pause()
        // In reverse AVFoundation timestamps a picture at its upper
        // boundary. Recompose at the paused clock, as for an exact seek.
        if reverse {
            if wanted == nil { redrawFrame() }
        } else if drawing === built?.late, let frame = ahead.last(where: { isFrame($0, at: currentTime) }) {
            late = frame
        }
        ahead.removeAll()
        redrawLate()
    }

    public func togglePlay() { isPlaying ? pause() : play() }

    /// Where the last seek is going until it has landed; a rebuild in the
    /// meantime goes there instead of back to the old time.
    private var wanted: Time?

    /// A new session or a playback jump supersedes even a seek still stepping.
    private func forgetSeek() {
        moves.navigation = nil
        wanted = nil
        restartTime = nil
        asks += 1
    }

    /// Seeks that reached their frame, for measuring how often the picture
    /// follows a scrub (`ui.perfTest`).
    public private(set) var seeksLanded = 0
    /// Pictures the compositor has made in this process (preview, stills and exports alike).
    public nonisolated static var picturesMade: Int { LayerCompositor.picturesMade }

    /// Seeks asked for, and the one running now. A seek asked for while
    /// another decodes does not cancel it: the running one goes on to the
    /// newest time once it has landed (chase), so a scrub shows a frame
    /// every time the decoder finishes one instead of none until the
    /// mouse stops.
    private var asks = 0
    // Reopening the files briefly leaves no composition to ask.
    private var frameRate: FrameRate = .fps60

    private let moves = PlayerMoves()

    /// The decoder or a rebuild can land the same request. Reveal it once,
    /// and only if it still belongs to the open project.
    private func revealNavigation(at time: Time) async {
        guard let request = moves.navigation else { return }
        let session = await media.editor.session
        guard moves.navigation === request else { return }
        moves.navigation = nil
        if !isPlaying, session?.instanceID == request.session { onNavigate?(time) }
    }

    fileprivate enum Move {
        case seek(Time)
        case step(Int)
        case jump(Jump, [EntityID]?, Project?)
    }

    /// Register on the main actor before follow() can wait on a rebuild.
    /// Resolve relative moves only when all earlier targets are known.
    @discardableResult
    fileprivate func move(_ move: Move, following: Bool = false, reveal: Bool = false) async -> Bool {
        await moves.run { [self] request in
            if case .step = move {
                request.pause = { [self] in if isPlaying { pause() } }
            }
            guard let session = await media.editor.session else {
                if following { await follow() }
                return nil
            }
            request.session = session.instanceID
            if following { await follow() }
            let target: () -> Time?
            switch move {
            case .seek(let t):
                request.absolute = true
                target = { t }
            case .step(let frames):
                // A count past any film goes to its end, and never past what a number holds.
                let count = Int64(max(-100_000_000, min(100_000_000, frames)))
                target = { [self] in currentTime + Time(ticks: frameRate.frameDuration.ticks * count) }
            case .jump(let j, let tracks, let supplied):
                let project: Project
                if let supplied { project = supplied } else { project = await session.project }
                target = { self.destination(j, in: project, tracks: tracks) }
            }
            let from = await session.revision
            #if DEBUG
            await beforeSeek?()
            #endif
            let current = await media.editor.session
            guard current === session else {
                // Other moves for that project may already be ready behind this one.
                moves.changedSession(to: current?.instanceID)
                return nil
            }
            #if DEBUG
            readyToSeek?()
            #endif
            return {
                guard let t = target() else {
                    // At the first or last cut the person still asked to see the playhead.
                    if reveal, !self.isPlaying { self.onNavigate?(self.currentTime) }
                    return
                }
                // A newer build may already have landed while this move waited.
                self.moves.navigation = reveal && !self.isPlaying ? request : nil
                self.aim(t, behind: from > self.revision || self.built == nil)
            }
        }
    }

    /// Returns once the playhead has landed on the newest time asked for.
    public func seek(_ t: Time) async {
        await move(.seek(t))
    }

    private func aim(_ t: Time, behind: Bool) {
        let asked = Time.max(.zero, t.snapped(to: frameRate))
        // After an edit the old end may be too short. Let the rebuild clamp it.
        restartTime = nil
        wanted = behind ? asked : Time.min(asked, duration)
        asks += 1
        guard !moves.decoding else { return }
        moves.decoding = true
        Task { @MainActor [weak self] in
            while let self {
                let ask = self.asks
                // With no item, replaceItem will land the seek on the new one.
                guard self.built != nil, let goal = self.wanted.map({ Time.min($0, self.duration) }) else { break }
                let item = self.player.currentItem
                let landed = await self.exactSeek(goal)
                if landed { self.seeksLanded += 1; self.settled(item) }
                // Landed on an item that is gone by now: the new one is still on its way there.
                if landed, ask == self.asks, self.wanted == goal, item === self.player.currentItem {
                    self.wanted = nil
                    await self.revealNavigation(at: goal)
                }
                if ask == self.asks { break }
            }
            self?.redrawLate()
            self?.moves.decoding = false
            self?.moves.drain()
        }
    }

    /// Counts seeks, so one still stepping gives way to a newer one.
    private var seeks = 0

    /// Seeks to a frame. Leading frames of open-GOP video (see `DecodeStart`)
    /// do not decode when jumped to, so there the player seeks to where
    /// in-order decoding can start and steps forward to the frame.
    /// False when the seek was cancelled (by a newer seek or a new item).
    @discardableResult
    private func exactSeek(_ target: Time) async -> Bool {
        seeks += 1
        let this = seeks
        let askAtStart = asks
        built?.late.landing()
        if late != target { late = nil }
        guard let built, let from = built.inOrderStart(at: target), from < target else {
            return await player.seek(to: cm(target), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        guard await player.seek(to: cm(from), toleranceBefore: .zero, toleranceAfter: .zero) else { return false }
        // Step one decoded frame at a time: a squeezed lead-in holds frames
        // closer together than the project frame rate, so a step count
        // computed from the frame rate would stop short (measured).
        let slack = Time(ticks: 240)   // 1 ms
        var steps = 0
        while rawTime < target - slack, steps < 600, let item = player.currentItem {
            let before = rawTime
            item.step(byCount: 1)
            steps += 1
            // A step lands asynchronously; wait for it (at most 100 ms).
            var waited = 0
            while rawTime == before, waited < 50 {
                try? await Task.sleep(nanoseconds: 2_000_000)
                waited += 1
            }
            // A newer time asked for (a scrub moving on) wins over a long step-through.
            guard this == seeks, asks == askAtStart else { return false }
            if rawTime == before { break }
        }
        #if DEBUG
        await afterLeadIn?()
        #endif
        guard this == seeks else { return false }
        // A step can pass a cut that starts on such a frame, or not move in
        // an item still loading (measured: one frame late, or at 0). The
        // playhead still belongs on the target; the app draws that frame's
        // exact picture over the player (FrameCapture).
        if rawTime > target + slack || rawTime < target - slack {
            return await player.seek(to: cm(target), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        return true
    }

    public func step(frames: Int, reveal: Bool = true) async {
        await move(.step(frames), reveal: reveal)
    }

    public enum Jump: String, CaseIterable, Sendable { case start, end, previousEdge, nextEdge }

    /// Start or end of the timeline, or the nearest clip edge before or after
    /// the playhead.
    public func jump(_ j: Jump, in project: Project, tracks: [EntityID]? = nil, reveal: Bool = true) async {
        await move(.jump(j, tracks, project), reveal: reveal)
    }

    private func destination(_ j: Jump, in project: Project, tracks: [EntityID]?) -> Time? {
        switch j {
        case .start: return .zero
        case .end: return duration
        case .previousEdge, .nextEdge:
            let chosen = project.tracks.filter { t in
                if let tracks { return tracks.contains(t.id) }
                return t.kind == .main
            }
            var edges = Set<Int64>([0, project.duration.ticks])
            for t in chosen { for c in t.clips { edges.insert(c.start.ticks); edges.insert(c.end.ticks) } }
            let now = (wanted ?? currentTime).ticks
            let target = j == .nextEdge ? edges.filter { $0 > now }.min() : edges.filter { $0 < now }.max()
            return target.map { Time(ticks: $0) }
        }
    }
}

extension Project {
    /// Whether a visible track shows HLG or PQ footage.
    var showsHDRFootage: Bool {
        let hdr = [kCVImageBufferTransferFunction_ITU_R_2100_HLG, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ].map { $0 as String }
        let assets = Set(media.filter { $0.info.video?.transfer.map(hdr.contains) == true }.map(\.id))
        guard !assets.isEmpty else { return false }
        return tracks.contains { t in t.kind != .audio && !t.hidden && t.clips.contains { assets.contains($0.asset) } }
    }
}

extension MediaTools {
    public static func playerTools(_ player: PlayerController) -> [Tool] {
        @Sendable func state() async -> JSONValue {
            await MainActor.run {
                .object([
                    "time": .number(player.currentTime.seconds),
                    "playing": .bool(player.isPlaying),
                    "rate": .number(Double(player.rate)),
                    "loop": player.loop.map { .object(["start": .number($0.start.seconds), "end": .number(Time.min($0.end, player.duration).seconds)]) } ?? .null,
                    "duration": .number(player.duration.seconds),
                    "revision": .number(Double(player.revision)),
                    "previewRange": player.previewRange.map { .string($0.rawValue) } ?? .null,
                    "displayHDR": player.displayHDR.map { .bool($0) } ?? .null,
                    "droppedFrames": .number(Double(player.droppedFrames)),
                    "error": player.lastError.map { .string($0) } ?? .null,
                    "soundError": player.soundProblem.map { .string($0.message) } ?? .null,
                ])
            }
        }
        return [
            Tool("player.state", .read, "Playhead time, whether it is playing, length, the revision it shows and the preview range: an HLG project plays as sdr unless it has HDR footage and the display has HDR (setting preview.dynamicRange: auto, project or sdr); export is not affected.") { _, _ in
                await player.follow()
                return await state()
            },
            Tool("player.play", .read, "Start playback from the playhead. Not recorded in the history.", [
                Parameter("rate", .number, "Speed; default 1"),
            ]) { _, args in
                await player.follow()
                let rate = Float(try args.double("rate") ?? 1)
                await player.play(rate: rate)
                return await state()
            },
            Tool("player.shuttle", .read, "Play forward or backward, doubling with each press up to 8×. Stop, or play at half speed.", [
                Parameter("action", .oneOf(PlayerController.Shuttle.allCases.map(\.rawValue)), "forward, reverse, stop, slowForward or slowReverse", required: true),
            ]) { _, args in
                guard let action = PlayerController.Shuttle(rawValue: try args.requiredString("action")) else {
                    throw EditorError.invalid("Choose forward, reverse, stop, slowForward or slowReverse", parameter: "action")
                }
                await player.follow()
                await player.shuttle(action)
                return await state()
            },
            Tool("player.pause", .read, "Pause playback.") { _, _ in
                await player.follow()
                await player.pause()
                return await state()
            },
            Tool("player.toggle", .read, "Play if paused, pause if playing (the space bar).") { _, _ in
                await player.follow()
                await player.togglePlay()
                return await state()
            },
            Tool("player.loop", .read, "Repeat a stretch of the timeline while playing, to look at a loop or one moment again and again.", [
                Parameter("start", .seconds, "Start; default 0"),
                Parameter("end", .seconds, "End; default the end of the project"),
                Parameter("off", .boolean, "true: stop repeating"),
            ]) { _, args in
                await player.follow()
                // Without an end it stays at the end of the project as that changes.
                let start = try args.time("start") ?? .zero, end = try args.time("end") ?? MediaAsset.stillDuration
                if try args.bool("off") == true { await player.setLoop(nil) } else {
                    guard end - start >= Time(seconds: 0.1), start >= .zero else { throw EditorError.invalid("the loop must be at least 0.1 s long", parameter: "end") }
                    await player.setLoop(TimeRange(start: start, end: end))
                }
                return await state()
            },
            Tool("player.step", .read, "Move the playhead by whole frames; negative goes back.", [
                Parameter("frames", .integer, "Frames to move, for example 1 or -10", required: true),
            ]) { _, args in
                await player.move(.step(try args.int("frames")!), following: true, reveal: EditContext.current.author.kind == .person)
                return await state()
            },
            Tool("player.seek", .read, "Move the playhead to a time (snapped to a frame).", [
                Parameter("time", .seconds, "Timeline time", required: true),
            ]) { editor, args in
                // A time clicked in one film says nothing about another.
                if EditContext.current.session != nil { _ = try await editor.requireSession() }
                await player.move(.seek(try args.time("time")!), following: true)
                return await state()
            },
            Tool("player.jump", .read, "Move the playhead to the start, the end, or the previous or next clip edge.", [
                Parameter("to", .oneOf(PlayerController.Jump.allCases.map(\.rawValue)), "start, end, previousEdge or nextEdge", required: true),
                Parameter("tracks", .array(.id), "Tracks whose clip edges count; default the main track"),
            ]) { editor, args in
                guard let j = PlayerController.Jump(rawValue: try args.requiredString("to")) else {
                    throw EditorError.invalid("to must be start, end, previousEdge or nextEdge", parameter: "to")
                }
                let tracks = try args.strings("tracks")?.map { EntityID($0) }
                if !(await player.move(.jump(j, tracks, nil), following: true, reveal: EditContext.current.author.kind == .person)) {
                    _ = try await editor.requireSession()
                }
                return await state()
            },
        ]
    }
}
