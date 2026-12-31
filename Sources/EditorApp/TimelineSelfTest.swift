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

/// One drag over the timeline as the mouse makes it, from picking up to letting go.
@MainActor
final class HandDrag {
    private let w: MainWindowController
    private var t: TimelineView { w.timeline }
    private let drop: FakeDrag?
    private var at: NSPoint = .zero, keys: NSEvent.ModifierFlags = []
    /// From the clip's start to where the mouse holds it.
    private var grab: CGFloat = 0

    /// Takes hold of a clip a quarter into it.
    init?(_ w: MainWindowController, clip: EntityID) {
        (self.w, drop) = (w, nil)
        guard let (i, k) = try? w.timeline.project?.locate(clip: clip), let track = w.timeline.project?.tracks[i],
              let p = w.timeline.point(at: track.clips[k].start, track: track.id) else { return nil }
        grab = min(60, w.timeline.xPosition(track.clips[k].end) - p.x) / 4 + 6
        at = NSPoint(x: p.x + grab, y: p.y)
        t.mouseDown(with: w.mouse(.leftMouseDown, at))
    }

    /// Brings files in from the right.
    init(_ w: MainWindowController, urls: [URL], layers: [EntityID] = []) {
        self.w = w
        let d = FakeDrag(urls, layers: layers, in: w.window)
        drop = d
        at = NSPoint(x: t.visibleRect.maxX - 60, y: t.visibleRect.maxY - 30)
        d.draggingLocation = t.convert(at, to: nil)
        t.keysHeld = { [weak self] in self?.keys ?? [] }
        _ = t.draggingEntered(d)
    }

    enum Goal { case track(EntityID), above, below }

    /// Goes there in steps, so that the start of what is held is at `time`.
    func move(to time: Time, _ goal: Goal, _ keys: NSEvent.ModifierFlags = []) {
        self.keys = keys
        for step in 1...8 {
            // Looked up each time: tracks move over for a new one.
            let y = switch goal {
            case .track(let id): t.point(at: time, track: id)?.y ?? at.y
            case .above: t.rows.first.map { t.openLanes.contains(.overlay) ? $0.y + $0.height / 2 : $0.y - 2 } ?? at.y
            case .below: t.rows.last.map { t.openLanes.contains(.audio) ? $0.y + $0.height / 2 : $0.y + $0.height + 6 } ?? at.y
            }
            let to = NSPoint(x: t.xPosition(time) + grab, y: y), left = CGFloat(9 - step)
            at = NSPoint(x: at.x + (to.x - at.x) / left, y: at.y + (to.y - at.y) / left)
            if let drop {
                drop.draggingLocation = t.convert(at, to: nil)
                _ = t.draggingUpdated(drop)
            } else {
                t.mouseDragged(with: w.mouse(.leftMouseDragged, at, keys))
            }
        }
    }

    /// One move of the mouse, with a file.
    func hold(at time: Time, _ track: EntityID) {
        guard let drop, let p = t.point(at: time, track: track) else { return }
        drop.draggingLocation = t.convert(p, to: nil)
        _ = t.draggingUpdated(drop)
    }

    /// Whether letting go here would do anything.
    var takes: Bool { t.plan?.commands.isEmpty == false }

    func letGo() {
        if let drop {
            if t.prepareForDragOperation(drop) { _ = t.performDragOperation(drop) }
            t.draggingEnded(drop)
        } else {
            t.mouseUp(with: w.mouse(.leftMouseUp, at, keys))
        }
        t.keysHeld = { NSEvent.modifierFlags }
    }

    func cancel() {
        if let drop { t.draggingExited(drop) } else { _ = t.cancelDrag() }
        t.keysHeld = { NSEvent.modifierFlags }
    }
}

extension MainWindowController {
    /// Drops files as a person would, without snapping.
    func drop(_ urls: [URL], at t: Time, track: EntityID) async {
        let d = HandDrag(self, urls: urls)
        d.move(to: t, .track(track), .control)
        d.letGo()
    }

    /// `ui.dragTest`: holds a clip or a file over the timeline as the mouse would, to look at it.
    func dragTool() -> Tool {
        let w = AppBox(value: self)
        return Tool("ui.dragTest", .manage, "Work the timeline's drags like a person and stop in the middle, to look at what is shown with ui.screenshot: picks up a clip, or files as from Finder or the library, holds it so that it starts at time on a track, and lets go or cancels. Call it again without clip and paths to go on with the one held.", [
            Parameter("clip", .string, "A clip on the timeline to pick up"),
            Parameter("paths", .array(.string), "Files to bring in"),
            Parameter("time", .number, "Where its start is held, in seconds"),
            Parameter("track", .string, "A track, or above or below for past the first and last one"),
            Parameter("keys", .array(.string), "Held keys: cmd, alt, ctrl"),
            Parameter("end", .oneOf(["hold", "drop", "cancel"]), "Default hold"),
        ]) { _, args in
            let clip = try args.string("clip"), paths = try args.strings("paths"), time = try args.time("time"), track = try args.string("track")
            let keys = try args.strings("keys") ?? [], end = try args.string("end") ?? "hold"
            return try await MainActor.run {
                let me = w.value
                if let paths { me.held = HandDrag(me, urls: paths.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }) }
                if let clip { me.held = HandDrag(me, clip: EntityID(clip)) }
                guard let d = me.held else { throw EditorError.invalid("nothing is held; name a clip or paths") }
                var flags: NSEvent.ModifierFlags = []
                for k in keys { flags.formUnion(k == "cmd" ? .command : k == "alt" ? .option : .control) }
                if let time { d.move(to: time, track == "above" ? .above : track == "below" ? .below : .track(EntityID(track ?? "")), flags) }
                let plan = me.timeline.plan
                let seen = JSONValue.object([
                    "takes": .bool(d.takes), "says": .string([plan?.label, plan?.note].compactMap { $0 }.joined(separator: "  ")),
                    "snappedTo": plan?.snappedTo.map { .number($0.seconds) } ?? .null,
                    "clips": .array((plan?.project.tracks ?? []).flatMap { t in t.clips.map { .object(["id": .string($0.id.raw), "track": .string(t.id.raw), "start": .number($0.start.seconds), "end": .number($0.end.seconds)]) } }),
                ])
                switch end {
                case "drop": d.letGo(); me.held = nil
                case "cancel": d.cancel(); me.held = nil
                default: break
                }
                return seen
            }
        }
    }

    /// The self-test's part on what is dragged over the timeline.
    func testDrags(asset: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        let before = timelineSettings
        defer {
            try? runtime.editor.settings.update { $0.timeline = before }
            dragSettingsChanged()
        }
        try runtime.editor.settings.update { $0.timeline = .init() }
        // Three clips on the main track and one over them, with nothing else around.
        guard let old = await currentProject(), let main = old.tracks.first(where: { $0.kind == .main })?.id, let file = try? old.asset(asset) else { return }
        for t in old.tracks where t.id != main { _ = try await call("track.remove", ["id": .string(t.id.raw), "force": .bool(true)]) }
        let clips = await currentProject()?.tracks.first?.clips.map(\.id.raw) ?? []
        if !clips.isEmpty { _ = try await call("clip.remove", ["ids": .array(clips.map { .string($0) })]) }
        func made(_ r: JSONValue) -> EntityID { EntityID(r["applied"]?.arrayValue?.first?["args"]?["id"]?.stringValue ?? "") }
        func add(_ track: EntityID, _ start: Double, _ length: Double) async throws -> EntityID {
            made(try await call("clip.add", ["asset": .string(asset.raw), "track": .string(track.raw), "start": .number(start), "sourceStart": .number(5), "sourceDuration": .number(length)]))
        }
        let a = try await add(main, 0, 4), b = try await add(main, 4, 4), c = try await add(main, 8, 4)
        let over = made(try await call("track.add", ["kind": .string("overlay"), "name": .string("Over")]))
        let o = try await add(over, 2, 3)
        guard let start = await currentProject() else { return }
        _ = await until { self.timeline.project?.tracks == start.tracks }
        timeline.select([])
        timeline.pixelsPerSecond = 40
        timeline.scrollView?.contentView.scroll(to: .zero)
        // A picture that the library does not have, 3 s long on the timeline or so.
        let png = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-uitest-\(UUID().uuidString).png")
        defer { try? FileManager.default.trashItem(at: png, resultingItemURL: nil) }
        let img = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { r in NSColor.systemTeal.setFill(); r.fill(); return true }
        if let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) { try rep.representation(using: .png, properties: [:])?.write(to: png) }
        let video = URL(fileURLWithPath: file.path), long = start.usualLength(of: file)

        func s(_ x: Double) -> Time { Time(seconds: x) }
        func told(_ p: Project?) -> String {
            (p?.tracks ?? []).map { t in "\(t.name): " + t.clips.map { "\($0.id.raw.suffix(4)) \($0.start.seconds)-\($0.end.seconds)" }.joined(separator: ", ") }.joined(separator: " | ")
        }
        func at(_ p: Project?, _ id: EntityID) -> Double { clip(p, id)?.start.seconds ?? -1 }
        /// What a drop made of the project; then one undo must bring back all of it.
        func result(_ name: String, held: Bool = true, _ want: (Project) -> Bool) async {
            let shown = timeline.shown?.tracks
            var now: Project?
            let ok = await until { now = await self.currentProject(); return now!.tracks != start.tracks && want(now!) }
            check(name, ok, told(now))
            _ = await until { self.timeline.plan == nil && self.timeline.project?.tracks == now?.tracks }
            if held { check("  (\(name)) as shown before letting go", now?.tracks.map { $0.clips.map(\.start) } == shown?.map { $0.clips.map(\.start) },
                  "shown \(shown?.map { $0.clips.map(\.start.seconds) } ?? []), now \(told(now))") }
            _ = handleKey("cmd+z")
            let back = await until { let p = await self.currentProject(); return p?.tracks == start.tracks && p?.media == start.media }
            check("  (\(name)) one undo takes it back", back, told(await currentProject()))
            _ = await until { self.timeline.project?.tracks == start.tracks }
        }

        // Between two clips of the main track: the gap opens before anything is applied.
        var d = HandDrag(self, urls: [video])
        d.move(to: s(4.6), .track(main))
        let live = timeline.shown
        check("a file held over the main track opens a gap", at(live, a) == 0 && at(live, b) == 4 + long.seconds && at(live, c) == 8 + long.seconds, told(live))
        check("nothing is applied while it is held", await currentProject()?.tracks == start.tracks, "")
        check("clips glide over", timeline.clipGlide.isMoving || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "")
        d.cancel()
        check("they go back when it leaves", timeline.shown?.tracks == start.tracks && timeline.drop == nil, told(timeline.shown))
        d = HandDrag(self, urls: [video])
        d.move(to: s(7), .track(main))
        d.letGo()
        await result("over the second half of a clip it goes after it") { at($0, b) == 4 && at($0, c) == 8 + long.seconds }

        // A picture nobody has imported, over a clip that is in the way.
        d = HandDrag(self, urls: [png])
        d.move(to: s(2.2), .track(over))
        check("on another track the clip in the way moves", at(timeline.shown, o) > 2 && at(timeline.shown, b) == 4, told(timeline.shown))
        d.letGo()
        await result("a new file is added and placed in one step") { $0.media.count == start.media.count + 1 && at($0, o) > 2 && at($0, b) == 4 }

        // Overwrite, by the switch and by ⌘.
        _ = try await call("ui.landing", ["mode": .string("overwrite")])
        check("the switch shows it", timelineBar.landing.mode == .overwrite, "")
        d = HandDrag(self, urls: [png])
        d.move(to: s(5), .track(main), .control)
        d.letGo()
        await result("Overwrite cuts away what it covers and moves nothing") { p in
            p.duration == start.duration && at(p, c) == 10 && clip(p, c)?.end == s(12) && p.tracks.first?.clips.contains { $0.start == s(5) } == true && clip(p, b)?.end == s(5)
        }
        d = HandDrag(self, urls: [png])
        d.move(to: s(4.5), .track(main), .command)
        check("⌘ makes room for this one, and the switch says so", at(timeline.shown, b) > 4 && timelineBar.landing.mode == .makeRoom, told(timeline.shown))
        d.cancel()
        check("the switch goes back", timelineBar.landing.mode == .overwrite, "")
        _ = try await call("ui.landing", [:])
        d = HandDrag(self, urls: [png])
        d.move(to: s(5), .track(main), [.option, .control])
        d.letGo()
        await result("⌥ goes in exactly there and splits the clip") { p in p.tracks.first?.clips.contains { $0.start == s(5) } == true && at(p, c) > 8 && p.tracks.first?.clips.count == 5 }

        // New tracks.
        d = HandDrag(self, urls: [png])
        d.move(to: s(1), .track(over))
        d.move(to: s(1), .above, .control)
        check("over the top a new track opens", timeline.openLanes == [.overlay] && timeline.plan?.note.contains("New track") == true, timeline.plan?.note ?? "")
        d.letGo()
        await result("dropping there makes the track and places the clip") { $0.tracks.count == start.tracks.count + 1 && $0.tracks.last?.clips.first?.start == s(1) }
        if let d = HandDrag(self, clip: o) {
            d.move(to: s(6), .above, .control)
            d.letGo()
            await result("a clip already here goes to a new track too") { $0.tracks.count == start.tracks.count + 1 && $0.tracks.last?.clips.first?.id == o && at($0, o) == 6 }
        }

        // Snapping: caught within 8 points, not with ⌃, not with the magnet off.
        if let d = HandDrag(self, clip: o) {
            d.move(to: s(8.1), .track(over))
            check("a clip catches on an edge", timeline.plan?.snappedTo == s(8) && at(timeline.shown, o) == 8, "\(timeline.plan?.snappedTo?.seconds ?? -1)")
            d.move(to: s(8.1), .track(over), .control)
            check("⌃ lets it go", timeline.plan?.snappedTo == nil && abs(at(timeline.shown, o) - 8.1) < 0.04, "")
            _ = try await call("ui.snap", ["on": .bool(false)])
            d.move(to: s(8.1), .track(over))
            check("so does the magnet", timeline.plan?.snappedTo == nil && timelineBar.magnet.state == .off, "")
            _ = try await call("ui.snap", [:])
            d.cancel()
            check("Escape puts a clip back", timeline.shown?.tracks == start.tracks, told(timeline.shown))
        }

        // At the edge of the window it scrolls, both ways.
        timeline.pixelsPerSecond = 200
        timeline.scrollView?.contentView.scroll(to: .zero)
        let right = timeline.time(atX: timeline.visibleRect.maxX - 8)
        d = HandDrag(self, urls: [png])
        d.move(to: right, .track(over))
        let away = await until(2) { self.timeline.visibleRect.minX > 100 }
        check("held at the right edge a drop scrolls the timeline", away, "\(timeline.visibleRect.minX)")
        d.move(to: timeline.time(atX: timeline.visibleRect.minX + timeline.header + 4), .track(over))
        let home = await until(3) { self.timeline.visibleRect.minX < 1 }
        check("and back at the left edge", home, "\(timeline.visibleRect.minX)")
        d.cancel()
        timeline.pixelsPerSecond = 40
        timeline.scrollView?.contentView.scroll(to: .zero)

        // A locked track says so instead of a beep.
        _ = try await call("track.set", ["id": .string(over.raw), "locked": .bool(true)])
        _ = await until { self.timeline.project?.tracks.last?.locked == true }
        let r = await runtime.editor.session?.revision
        d = HandDrag(self, urls: [png])
        d.move(to: s(5), .track(over))
        check("a locked track says it is locked", timeline.plan?.refused == over && timeline.plan?.label == "Track is locked" && !d.takes, timeline.plan?.label ?? "")
        d.letGo()
        check("and takes nothing", await runtime.editor.session?.revision == r && timeline.plan == nil, "")
        _ = handleKey("cmd+z")
        _ = await until { self.timeline.project?.tracks == start.tracks }

        // From the library with Return, at the playhead.
        _ = try await call("player.seek", ["time": .number(3.5)])
        _ = await until { self.timeline.playhead == s(3.5) }
        mediaPanel.select([asset])
        mediaPanel.addAtPlayhead()
        await result("the library puts footage between the clips at the playhead", held: false) { at($0, a) == 0 && at($0, b) == 4 + long.seconds }
    }
}
