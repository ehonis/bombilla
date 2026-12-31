import AppKit
import EditorCore
import EditorKit

/// A drag from outside as the system would report it, for the self-test.
@MainActor
final class FakeDrag: NSObject, @preconcurrency NSDraggingInfo {
    let board = NSPasteboard(name: .init("bombilla-selftest-\(UUID().uuidString)"))
    weak var window: NSWindow?
    var draggingLocation: NSPoint = .zero
    let draggingSequenceNumber = 1

    init(_ urls: [URL], layers: [EntityID] = [], in window: NSWindow?) {
        self.window = window
        super.init()
        board.clearContents()
        board.writeObjects(urls as [NSURL] + layers.map { id in
            let i = NSPasteboardItem()
            i.setString(id.raw, forType: MediaPoolPanel.layerType)
            return i
        })
    }

    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { board }
    var draggingSource: Any? { nil }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

extension MainWindowController {
    /// Drops files as a person would, coming in from the side.
    func drop(_ urls: [URL], layers: [EntityID] = [], at t: Time, track: EntityID, keys: NSEvent.ModifierFlags = .control) async {
        guard let p = timeline.point(at: t, track: track) else { return }
        let d = FakeDrag(urls, layers: layers, in: window)
        timeline.keysHeld = { keys }
        defer { timeline.keysHeld = { NSEvent.modifierFlags } }
        d.draggingLocation = timeline.convert(NSPoint(x: p.x + 60, y: p.y), to: nil)
        _ = timeline.draggingEntered(d)
        d.draggingLocation = timeline.convert(p, to: nil)
        _ = timeline.draggingUpdated(d)
        _ = timeline.performDragOperation(d)
        timeline.draggingEnded(d)
    }
}
