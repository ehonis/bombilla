import AppKit
import EditorKit
import QuickLookUI
import SwiftUI

/// What the person can do with a finished file, as with any file of the Mac. Only their own click
/// gets here: there is no tool for any of it, since sharing sends the film to somebody.
@MainActor enum FinishedFile {
    #if DEBUG
    /// The self-test sees what would be opened or shared. No other app gets it then.
    static var instead: ((_ what: String, _ file: URL) -> Void)?
    private static func stands(_ what: String, _ file: URL) -> Bool { instead?(what, file); return instead != nil }
    #else
    private static func stands(_ what: String, _ file: URL) -> Bool { false }
    #endif
    private static var picker: NSSharingServicePicker?

    static func open(_ u: URL) { if !stands("open", u) { NSWorkspace.shared.open(u) } }
    static func reveal(_ u: URL) { if !stands("reveal", u) { NSWorkspace.shared.activateFileViewerSelecting([u]) } }

    static func share(_ u: URL, from v: NSView, _ edge: NSRectEdge = .minY) {
        if stands("share", u) { return }
        let p = NSSharingServicePicker(items: [u])
        picker = p
        p.show(relativeTo: v.bounds, of: v, preferredEdge: edge)
    }

    #if DEBUG
    /// The self-test has one of its own, so what the person copied stays.
    static var board = NSPasteboard.general
    #else
    private static var board: NSPasteboard { .general }
    #endif
    static func copy(_ u: URL) {
        board.clearContents()
        board.writeObjects([u as NSURL])
    }
}

/// The part of a finished file's row that is the file: a double-click opens it, it can be dragged
/// out, and a right-click has the rest.
final class FileGrip: NSView, NSDraggingSource, KeepsKeysAfterClick, TakesKeys {
    var file = ShownFile(path: "/", mark: "") { didSet { if file != oldValue { setAccessibilityLabel(file.name); toolTip = file.path } } }
    var picture: NSImage?
    /// Whether the file is still the one of this row; says so when not.
    var isThere: (ShownFile) async -> Bool = { await $0.isThere() == true }
    var verify: () -> Void = {}
    #if DEBUG
    /// What was dragged, in the self-test: a drag of its own would follow the real mouse.
    var testBoard: NSPasteboard?
    #endif
    private var from: NSPoint?
    private let looks = Looks()

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityCustomActions(Act.allCases.map { act in NSAccessibilityCustomAction(name: act.rawValue) { [weak self] in self?.run(act); return true } })
    }
    required init?(coder: NSCoder) { fatalError() }

    enum Act: String, CaseIterable { case open = "Open", look = "Quick Look", reveal = "Show in Finder", share = "Share…", copy = "Copy", verify = "Verify File" }

    /// One after the other, each once it is sure that the file is the one of this row.
    private var acting: Task<Void, Never>?
    @discardableResult func run(_ act: Act) -> Task<Void, Never> {
        let file = file, before = acting
        let now = Task {
            await before?.value
            if await isThere(file) { perform(act, file) }
        }
        acting = now
        return now
    }

    private func perform(_ act: Act, _ file: ShownFile) {
        switch act {
        case .open: FinishedFile.open(file.url)
        case .look: look(file)
        case .reveal: FinishedFile.reveal(file.url)
        case .share: FinishedFile.share(file.url, from: self)
        case .copy: FinishedFile.copy(file.url)
        case .verify: verify()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? { makeMenu() }
    func makeMenu() -> NSMenu {
        let m = NSMenu()
        for act in Act.allCases {
            if act == .verify { m.addItem(.separator()) }
            let i = NSMenuItem(title: act.rawValue, action: #selector(picked(_:)), keyEquivalent: "")
            (i.target, i.representedObject) = (self, act.rawValue)
            m.addItem(i)
        }
        return m
    }
    @objc private func picked(_ i: NSMenuItem) { (i.representedObject as? String).flatMap(Act.init).map(run) }

    override func accessibilityPerformPress() -> Bool { run(.open); return true }

    // MARK: mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        from = convert(e.locationInWindow, from: nil)
        if e.clickCount == 2 { from = nil; run(.open) }
    }
    override func mouseUp(with e: NSEvent) { from = nil }

    override func mouseDragged(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard let from, hypot(p.x - from.x, p.y - from.y) > 4 else { return }
        self.from = nil
        let file = file
        Task { if await isThere(file) { drag(file, from: p, with: e) } }
    }

    private func drag(_ file: ShownFile, from p: NSPoint, with e: NSEvent) {
        #if DEBUG
        if let testBoard { testBoard.clearContents(); testBoard.writeObjects([file.url as NSURL]); return }
        #endif
        // Let go of meanwhile, there is nothing to drag.
        guard NSEvent.pressedMouseButtons & 1 == 1, window != nil else { return }
        let item = NSDraggingItem(pasteboardWriter: file.url as NSURL)
        let image = picture ?? NSWorkspace.shared.icon(forFile: file.path)
        let k = 64 / max(1, image.size.width, image.size.height), size = NSSize(width: image.size.width * k, height: image.size.height * k)
        item.setDraggingFrame(NSRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height), contents: image)
        beginDraggingSession(with: [item], event: e, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    // MARK: keys

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { NSApp.isFullKeyboardAccessEnabled && super.canBecomeKeyView }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: Theme.controlRadius, yRadius: Theme.controlRadius).fill() }
    func takes(_ key: String) -> Bool { ["space", "return", "cmd+c"].contains(key) }
    override func keyDown(with e: NSEvent) {
        switch e.charactersIgnoringModifiers {
        case " ": run(.look)
        case "\r": run(.open)
        default: super.keyDown(with: e)
        }
    }
    @objc func copy(_ sender: Any?) { run(.copy) }

    // MARK: Quick Look

    private func look(_ file: ShownFile) {
        window?.makeFirstResponder(self)
        looks.file = file.url
        #if DEBUG
        if let instead = FinishedFile.instead { return instead("look", file.url) }
        #endif
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible { panel.orderOut(nil) } else { panel.makeKeyAndOrderFront(nil) }
    }
    // AppKit asks the responders for these on the main thread, though it doesn't say so.
    override nonisolated func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override nonisolated func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { QLPreviewPanel.shared().dataSource = looks }
    }
    override nonisolated func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { QLPreviewPanel.shared().dataSource = nil }
    }

    private final class Looks: NSObject, @preconcurrency QLPreviewPanelDataSource {
        @MainActor var file = URL(fileURLWithPath: "/")
        @MainActor func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { 1 }
        @MainActor func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { file as NSURL }
    }
}

/// Keeps the grip of a row, so its buttons open what belongs to the same file.
@MainActor final class GripHolder { weak var grip: FileGrip? }

struct FileGripView: NSViewRepresentable {
    let file: ShownFile
    let holder: GripHolder
    var picture: NSImage?
    let isThere: (ShownFile) async -> Bool
    let verify: () -> Void

    func makeNSView(context: Context) -> FileGrip { let g = FileGrip(); fill(g); return g }
    func updateNSView(_ g: FileGrip, context: Context) { fill(g) }
    private func fill(_ g: FileGrip) {
        (g.file, g.picture, g.isThere, g.verify) = (file, picture, isThere, verify)
        holder.grip = g
    }
}

/// A button that something opens at: the system's picker, or a menu.
struct AnchorButton: NSViewRepresentable {
    let title: String
    var symbol: String?
    var look = SoftButton.Look.plain
    let act: (NSView) -> Void
    @Environment(\.isEnabled) private var enabled

    @MainActor final class Coordinator: NSObject {
        var act: (NSView) -> Void = { _ in }
        @objc func pressed(_ b: SoftButton) { act(b) }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SoftButton {
        let b = SoftButton(frame: .zero)
        (b.target, b.action) = (context.coordinator, #selector(Coordinator.pressed(_:)))
        return b
    }
    func updateNSView(_ b: SoftButton, context: Context) {
        context.coordinator.act = act
        if b.title != title { b.title = title }
        if let symbol {
            b.image = Theme.symbol(symbol, 12, .medium, title)
            (b.imagePosition, b.side, b.toolTip) = (.imageOnly, 26, title)
            b.setAccessibilityLabel(title)
        }
        (b.look, b.isEnabled) = (look, enabled)
    }
    func sizeThatFits(_ p: ProposedViewSize, nsView b: SoftButton, context: Context) -> CGSize? { b.intrinsicContentSize }
}
