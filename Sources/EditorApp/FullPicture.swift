import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    func showFullPicture(_ on: Bool) throws {
        guard on else { fullPicture?.leave(); return }
        guard fullPicture == nil else { return }
        guard project != nil, place.showsPicture, let screen = window?.screen, window?.attachedSheet == nil else {
            throw EditorError.invalid("Open a film in Edit, Color or Export first")
        }
        let picture = FullPicture(self, screen)
        fullPicture = picture
        picture.makeKeyAndOrderFront(nil)
        picture.reveal()
        Accessibility.announce("Full-screen picture. Escape to return.", in: picture)
    }
}

/// A second surface for the same clock. The editor, its split views and
/// the person's place in it stay exactly where they are.
@MainActor
final class FullPicture: NSWindow {
    private weak var owner: MainWindowController?
    private let film = PlayerView()
    private let controls = NSStackView()
    var controlsHidden: Bool { controls.isHidden }
    private let play = PlayButton()
    private let time = NSTextField(labelWithString: "")
    private let display: NSNumber?
    private var hiding: Task<Void, Never>?
    override var canBecomeKey: Bool { true }

    init(_ owner: MainWindowController, _ screen: NSScreen) {
        self.owner = owner
        display = screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        title = "Full-screen picture"
        isReleasedWhenClosed = false
        backgroundColor = .black
        collectionBehavior = [.fullScreenAuxiliary]
        level = .init(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        acceptsMouseMovedEvents = true
        film.canvas = owner.playerView.canvas
        film.overlay.isHidden = true
        film.unregisterDraggedTypes()
        film.player = owner.runtime.player.player
        contentView = film
        play.isBordered = false
        play.target = self
        play.action = #selector(toggle)
        play.toolTip = "Play or pause"
        play.setAccessibilityLabel("Play")
        time.setAccessibilityLabel("Playhead time")
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        time.font = Theme.digits(17)
        time.textColor = Theme.text
        func button(_ symbol: String, _ label: String, _ action: Selector) -> SoftButton {
            let b = SoftButton(image: Theme.symbol(symbol, 16, .medium, label)!, target: self, action: action)
            b.toolTip = label
            b.setAccessibilityLabel(label)
            b.look = .bare
            b.side = 36
            return b
        }
        controls.setViews([time, button("chevron.backward", "Back one frame", #selector(back)), play,
                           button("chevron.forward", "Forward one frame", #selector(forward)),
                           button("arrow.down.right.and.arrow.up.left", "Leave full screen (Esc)", #selector(leave))], in: .leading)
        controls.edgeInsets = .init(top: 10, left: 22, bottom: 10, right: 14)
        controls.spacing = 14
        controls.wantsLayer = true
        controls.layer?.backgroundColor = Theme.pane.withAlphaComponent(0.96).cgColor
        controls.layer?.cornerRadius = Theme.cardRadius
        controls.translatesAutoresizingMaskIntoConstraints = false
        film.addSubview(controls)
        NSLayoutConstraint.activate([controls.centerXAnchor.constraint(equalTo: film.centerXAnchor),
                                     controls.bottomAnchor.constraint(equalTo: film.bottomAnchor, constant: -40)])
        updatePicture()
    }

    func updatePicture() {
        guard let owner else { return }
        let p = owner.runtime.player
        if film.stillImage !== owner.playerView.stillImage { film.showStill(owner.playerView.stillImage) }
        guard !controls.isHidden else { return }
        let rate = Stage.speedText(p.player.rate)
        let text = MainWindowController.format(p.currentTime) + (rate.isEmpty ? "" : "  " + rate)
        if time.stringValue != text { time.stringValue = text }
        play.playing = p.isPlaying
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .mouseMoved || event.type == .leftMouseDown { reveal() }
        super.sendEvent(event)
    }

    func reveal() {
        NSCursor.setHiddenUntilMouseMoves(false)
        controls.isHidden = false
        updatePicture()
        hiding?.cancel()
        hiding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            controls.isHidden = true
            if isKeyWindow { hidePointer() }
        }
    }

    func take(_ key: String, code: UInt16, held: Bool) -> Bool {
        guard let owner else { return false }
        if MainWindowController.appShortcuts.contains(key) { return false }
        let b = owner.binding(key)
        if code == 53 || b?.tool == "ui.fullPicture" {
            if !held { leave() }
            return true
        }
        if owner.shuttle.take(b, code: code, held: held) { return true }
        guard let b, b.tool.hasPrefix("player.") || owner.keyTool(b.tool) == nil else { return true }
        if !held || b.tool != "player.toggle" { owner.runKey(b) }
        return true
    }

    @objc private func toggle() { owner?.runtime.player.togglePlay() }
    @objc private func back() { step(-1) }
    @objc private func forward() { step(1) }
    private func step(_ frames: Int) {
        guard let p = owner?.runtime.player else { return }
        p.pause()
        Task { await p.step(frames: frames) }
    }

    @objc private func screensChanged() {
        guard let display, let screen = NSScreen.screens.first(where: {
            $0.deviceDescription[.init("NSScreenNumber")] as? NSNumber == display
        }) else { leave(); return }
        setFrame(screen.frame, display: true)
    }

    override func resignKey() {
        super.resignKey()
        NSCursor.setHiddenUntilMouseMoves(false)
    }

    override func becomeKey() {
        super.becomeKey()
        if controls.isHidden { hidePointer() }
    }

    private func hidePointer() {
        if frame.contains(NSEvent.mouseLocation) { NSCursor.setHiddenUntilMouseMoves(true) }
    }

    override func close() {
        leave()
        super.close()
    }

    private func restorePointer() {
        hiding?.cancel()
        NSCursor.setHiddenUntilMouseMoves(false)
    }

    @objc func leave() {
        restorePointer()
        NotificationCenter.default.removeObserver(self)
        owner?.shuttle.cancel()
        film.player = nil
        orderOut(nil)
        if NSApp.isActive { owner?.window?.makeKeyAndOrderFront(nil) }
        owner?.fullPicture = nil
        Accessibility.announce("Left full-screen picture", in: owner?.window)
    }
}
