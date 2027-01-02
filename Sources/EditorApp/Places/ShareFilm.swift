import AVKit
import EditorKit
import Posting
import SwiftUI

/// A finished file, played with AVKit's own controls. Only one plays at a time, and none holds
/// its file once it is out of sight.
final class FilmPlayer: AVPlayerView, KeepsKeysAfterClick, TakesKeys {
    private static let all = NSHashTable<FilmPlayer>.weakObjects()
    private(set) var path = ""
    private var file = ShownFile(path: "", mark: "")
    private var watch: NSKeyValueObservation?
    /// It plays, started by whichever control.
    var onStart: () -> Void = {}
    /// Somebody wants to see it, and it is being asked whether the file is still this film.
    private var wanted = false
    /// It was asked, and what plays now is that film.
    private var sure = false

    /// Something else plays now, or the place was left.
    static func pauseAll(but one: FilmPlayer? = nil) { for p in all.allObjects where p !== one { p.wanted = false; p.player?.pause() } }
    /// A disk leaves: nothing may keep it from going.
    static func letGo() { for p in all.allObjects { p.close() } }

    /// `mark` tells one file from the next at the same path.
    func show(_ path: String, mark: String, play: Bool = false) {
        guard self.path != path + mark else { return }
        close()
        file = ShownFile(path: path, mark: mark)
        self.path = path + mark
        Self.all.add(self)
        (controlsStyle, allowsPictureInPicturePlayback, showsFullScreenToggleButton, videoGravity) = (.inline, false, false, .resizeAspect)
        let player = player ?? AVPlayer()
        self.player = player
        watch = player.observe(\.timeControlStatus) { [weak self] _, _ in Task { @MainActor in self?.turned() } }
        wanted = play
        ask()
    }

    /// Goes on once it is known that the file is this film: another one under its name is not shown
    /// for it. A disk that doesn't answer holds up nobody, and then nothing plays.
    private func ask() {
        let asked = file
        Task { [weak self] in
            let there = await asked.isThere()
            guard let self, file == asked, !path.isEmpty, let player else { return }
            guard there == true else {
                if there == nil, wanted { (NSApp.delegate as? AppDelegate)?.window?.show(asked.noAnswer) }
                return close()
            }
            if player.currentItem == nil { player.replaceCurrentItem(with: AVPlayerItem(url: asked.url)) }
            if wanted { start(player) }
        }
    }

    private func start(_ player: AVPlayer) {
        (wanted, sure) = (false, true)
        if let item = player.currentItem, item.duration.isNumeric, player.currentTime() >= item.duration { player.seek(to: .zero) }
        player.play()
    }

    /// It started or stopped, by whichever control.
    private func turned() {
        guard let player, player.currentItem != nil, player.timeControlStatus != .paused else { return sure = false }
        // AVKit's own button starts it right away: it waits here for the answer.
        guard sure else {
            player.pause()
            wanted = true
            return ask()
        }
        onStart()
        Self.pauseAll(but: self)
        guard let owner = (NSApp.delegate as? AppDelegate)?.window else { return }
        if owner.runtime.player.isPlaying { owner.runtime.player.pause() }
        owner.footagePlace.card.viewer.pause()
    }

    func close() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        (watch, path, wanted, sure) = (nil, "", false, false)
    }

    override func viewWillMove(toWindow w: NSWindow?) {
        super.viewWillMove(toWindow: w)
        if w == nil { wanted = false; player?.pause() }
    }

    override var acceptsFirstResponder: Bool { true }
    func takes(_ key: String) -> Bool { ["space", "left", "right"].contains(key) }

    /// The window leaves the keyboard with the timeline after a click. Here Space is this film's.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if hit != nil, NSApp.currentEvent?.type == .leftMouseDown, window?.firstResponder !== self {
            DispatchQueue.main.async { [weak self] in _ = self.map { $0.window?.makeFirstResponder($0) } }
        }
        return hit
    }

    override func keyDown(with e: NSEvent) {
        guard e.charactersIgnoringModifiers == " ", player != nil else { return super.keyDown(with: e) }
        toggle()
    }

    func toggle() {
        guard !file.path.isEmpty else { return }
        if wanted || (player.map { $0.timeControlStatus != .paused } ?? false) {
            wanted = false
            player?.pause()
        } else if path.isEmpty {
            // It was not there, or its disk was silent. That can be over.
            show(file.path, mark: file.mark, play: true)
        } else {
            wanted = true
            ask()
        }
    }
}

struct FilmView: NSViewRepresentable {
    let path: String, mark: String
    var play = false
    var holder: FilmHolder?
    var onStart: () -> Void = {}

    init(_ file: VideoFile, holder: FilmHolder, onStart: @escaping () -> Void) { (path, mark, self.holder, self.onStart) = (file.path, file.fingerprint, holder, onStart) }
    init(path: String, mark: String, play: Bool) { (self.path, self.mark, self.play) = (path, mark, play) }

    func makeNSView(context: Context) -> FilmPlayer {
        let v = FilmPlayer()
        v.onStart = onStart
        holder?.player = v
        v.show(path, mark: mark, play: play)
        return v
    }
    func updateNSView(_ v: FilmPlayer, context: Context) { v.onStart = onStart; v.show(path, mark: mark) }
    static func dismantleNSView(_ v: FilmPlayer, coordinator: ()) { v.close() }
}

/// Lets a button beside a player start it.
@MainActor final class FilmHolder { weak var player: FilmPlayer? }

/// The open draft's film, beside what is written about it.
struct SharePicture: View {
    let file: VideoFile
    /// Another file is at its path now: nothing to play.
    var isOther = false
    @State private var holder = FilmHolder()
    /// The file that was started. AVKit shows its controls only under the mouse, so until then a mark says it plays.
    @State private var started = ""

    var body: some View {
        FilmView(file, holder: holder) { started = file.path + file.fingerprint }
            .background(Color(Theme.stage))
            .accessibilityLabel("The finished film, \(file.name)")
            .overlay {
                if !isOther, started != file.path + file.fingerprint {
                    Button { holder.player?.toggle() } label: {
                        Image(systemName: "play.fill").font(.system(size: 20)).foregroundStyle(.white)
                            .frame(width: 52, height: 52).background(.black.opacity(0.55), in: .circle).contentShape(.circle)
                    }
                    .buttonStyle(.plain).help("Play the finished film").accessibilityLabel("Play \(file.name)")
                }
            }
    }
}

/// The film of a draft in a narrow window: its picture, which plays it over the page.
struct FilmButton: View {
    let file: VideoFile, image: NSImage?
    @State private var shown = false

    var body: some View {
        Button { shown = true } label: {
            Thumbnail(image: image, tall: file.isTall)
                .overlay { Image(systemName: "play.fill").font(.system(size: 15)).foregroundStyle(.white).shadow(radius: 3) }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Play \(file.name)")
        .accessibilityLabel("Play \(file.name)")
        .popover(isPresented: $shown, arrowEdge: .trailing) { FilmPopover(path: file.path, mark: file.fingerprint, shape: CGSize(width: file.width, height: file.height)) }
    }
}

/// A finished file over the page, started by the click that opened it.
struct FilmPopover: View {
    let path: String, mark: String, shape: CGSize

    private var size: CGSize {
        let k = min(460 / max(1, shape.width), 480 / max(1, shape.height))
        return CGSize(width: max(200, shape.width * k), height: max(160, shape.height * k))
    }

    var body: some View {
        FilmView(path: path, mark: mark, play: true)
            .frame(width: size.width, height: size.height)
            .background(Color(Theme.stage))
            .accessibilityLabel("The finished film, \((path as NSString).lastPathComponent)")
    }
}
