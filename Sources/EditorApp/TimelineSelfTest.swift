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

    /// Presses the button somewhere on the timeline.
    init(_ w: MainWindowController, at p: NSPoint, _ keys: NSEvent.ModifierFlags = [], clicks: Int = 1) {
        (self.w, drop, at, self.keys) = (w, nil, p, keys)
        t.mouseDown(with: w.mouse(.leftMouseDown, p, keys, clicks: clicks))
    }

    /// Goes to a place in steps.
    func go(_ to: NSPoint, _ keys: NSEvent.ModifierFlags = []) {
        self.keys = keys
        let from = at
        for step in 1...6 {
            let f = CGFloat(step) / 6
            at = NSPoint(x: from.x + (to.x - from.x) * f, y: from.y + (to.y - from.y) * f)
            t.mouseDragged(with: w.mouse(.leftMouseDragged, at, keys))
        }
    }

    /// The same, from where it is.
    func go(by dx: CGFloat, _ dy: CGFloat, _ keys: NSEvent.ModifierFlags = []) { go(NSPoint(x: at.x + dx, y: at.y + dy), keys) }

    /// Takes hold of a clip a quarter into it.
    init?(_ w: MainWindowController, clip: EntityID, _ keys: NSEvent.ModifierFlags = []) {
        (self.w, drop) = (w, nil)
        guard let (i, k) = try? w.timeline.project?.locate(clip: clip), let track = w.timeline.project?.tracks[i],
              let p = w.timeline.point(at: track.clips[k].start, track: track.id) else { return nil }
        grab = min(60, w.timeline.xPosition(track.clips[k].end) - p.x) / 4 + 6
        at = NSPoint(x: p.x + grab, y: p.y)
        self.keys = keys
        t.mouseDown(with: w.mouse(.leftMouseDown, at, keys))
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
        if let drop { t.draggingExited(drop) } else if !t.cancelDrag() { t.mouseUp(with: w.mouse(.leftMouseUp, at, keys)) }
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

    /// A key pressed in the window, through the app's own events; `again` as it repeats while it is held.
    func press(_ code: UInt16, _ text: String, _ keys: NSEvent.ModifierFlags, again: Bool = false) {
        // AppKit routes menu shortcuts through the key window. Another app
        // can have come forward since the previous event.
        if keys.contains(.command) { comeForward() }
        let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: keys, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0,
                                 context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: again, keyCode: code)
        if let e { NSApp.postEvent(e, atStart: false) }
    }

    #if DEBUG
    /// `ui.dragTest`: holds a clip or a file over the timeline as the mouse would, to look at it.
    func dragTool() -> Tool {
        let w = AppBox(value: self)
        return Tool("ui.dragTest", .manage, "Work the timeline's drags like a person and stop in the middle, to look at what is shown with ui.screenshot: picks up a clip, or files as from Finder or the library, holds it so that it starts at time on a track, and lets go or cancels. Call it again without clip and paths to go on with the one held.", [
            Parameter("clip", .string, "A clip on the timeline to pick up"),
            Parameter("copy", .boolean, "Pick it up with ⌥ down, for a copy"),
            Parameter("paths", .array(.string), "Files to bring in"),
            Parameter("time", .number, "Where its start is held, in seconds"),
            Parameter("track", .string, "A track, or above or below for past the first and last one"),
            Parameter("keys", .array(.string), "Held keys: cmd, alt, ctrl"),
            Parameter("end", .oneOf(["hold", "drop", "cancel"]), "Default hold"),
        ]) { _, args in
            let clip = try args.string("clip"), paths = try args.strings("paths"), time = try args.time("time"), track = try args.string("track")
            let copy = try args.bool("copy") ?? false, keys = try args.strings("keys") ?? [], end = try args.string("end") ?? "hold"
            return try await MainActor.run {
                let me = w.value
                var flags: NSEvent.ModifierFlags = []
                for k in keys {
                    guard let f = ["cmd": NSEvent.ModifierFlags.command, "alt": .option, "ctrl": .control][k] else { throw EditorError.invalid("keys are cmd, alt and ctrl, not \(k)", parameter: "keys") }
                    flags.formUnion(f)
                }
                // One mouse holds one thing.
                if paths != nil || clip != nil { me.held?.cancel(); me.held = nil }
                if let paths { me.held = HandDrag(me, urls: paths.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }) }
                if let clip { me.held = HandDrag(me, clip: EntityID(clip), copy ? .option : []) }
                guard let d = me.held else { throw EditorError.invalid("nothing is held; name a clip or paths") }
                if let time { d.move(to: time, track == "above" ? .above : track == "below" ? .below : .track(EntityID(track ?? "")), flags) }
                let plan = me.timeline.plan
                let seen = JSONValue.object([
                    "takes": .bool(d.takes), "says": .string([plan?.label, plan?.note, plan?.cost].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ")),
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
    #endif

    /// Making room where there is some, and for several clips at once. Each is
    /// dragged by the mouse, and whole tracks are compared.
    private func testRoom(_ main: EntityID, _ over: EntityID, _ asset: EntityID, _ a: EntityID, _ b: EntityID, _ c: EntityID, _ o: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        func s(_ x: Double) -> Time { Time(seconds: x) }
        func id(_ r: JSONValue) -> EntityID { EntityID(r["applied"]?.arrayValue?.first?["args"]?["id"]?.stringValue ?? "") }
        guard let before = await currentProject() else { return }
        // Main: a 0-4, a gap, c 8-12, a gap, e 16-18. A track of sound: bed 0-10, tap 14-14.5.
        _ = try await call("clip.remove", ["ids": .array([.string(b.raw)]), "ripple": .bool(false)])
        let sound = id(try await call("track.add", ["kind": .string("audio"), "name": .string("Beds")]))
        func add(_ track: EntityID, _ start: Double, _ length: Double, from: Double = 5) async throws -> EntityID {
            let r = try await call("clip.add", ["asset": .string(asset.raw), "track": .string(track.raw), "start": .number(start), "sourceStart": .number(from), "sourceDuration": .number(length)])
            return id(r)
        }
        // Another part of the file than a shows, else the bed is a's own sound and goes with it.
        let e = try await add(main, 16, 2), bed = try await add(sound, 0, 10, from: 3), tap = try await add(sound, 14, 0.5)
        guard let start = await currentProject() else { return }
        _ = await until { self.timeline.project?.tracks == start.tracks }
        testShortSound(tap, check)
        let names = [a: "a", c: "c", e: "e", o: "o", bed: "bed", tap: "tap"]
        /// "main: a 0-4, c 8-12", every clip in its order with its whole range.
        func told(_ p: Project?) -> String {
            (p?.tracks ?? []).map { t in t.clips.map { k in
                let same = clip(start, k.id).map { $0.duration == k.duration && $0.sourceStart == k.sourceStart } == true
                return "\(names[k.id] ?? "?") \((k.start.seconds * 100).rounded() / 100)" + (same ? "" : " changed")
            }.joined(separator: ", ") }.joined(separator: " | ")
        }
        /// Drags `held` from the clip `by` and says what the drag showed; the project must become just that.
        func moved(_ name: String, _ by: EntityID, _ held: [EntityID], to t: Double, _ track: EntityID, _ keys: NSEvent.ModifierFlags = .control, _ want: String) async {
            timeline.select(held)
            let revision = await runtime.editor.session?.revision
            guard let d = HandDrag(self, clip: by) else { return check(name, false, "the clip is not there") }
            d.move(to: s(t), .track(track), keys)
            let shown = told(timeline.shown), says = [timeline.plan?.label, timeline.plan?.note, timeline.plan?.cost].compactMap { $0 }.joined(separator: "  "), takes = d.takes
            check(name, shown == want, "\(shown)  says \(says)")
            d.letGo()
            _ = await until { self.timeline.plan == nil }
            let now = await currentProject()
            check("  (\(name)) as shown before letting go", told(now) == shown, told(now))
            let steps = await runtime.editor.session?.revision != revision
            check("  (\(name)) \(takes ? "one step" : "no step")", steps == takes, "")
            if steps { _ = handleKey("cmd+z") }
            _ = await until { let p = await self.currentProject(); return p?.tracks == start.tracks && self.timeline.project?.tracks == start.tracks }
        }
        let still = "bed 0.0, tap 14.0"
        await moved("a clip goes into a gap and nothing else moves", o, [o], to: 4.2, main, .control, "a 0.0, o 4.0, c 8.0, e 16.0 |  | \(still)")
        await moved("a clip nudged beside a gap stays", a, [a], to: 0.4, main, .control, "a 0.0, c 8.0, e 16.0 | o 2.0 | \(still)")
        await moved("what comes along goes to the nearer side of a long clip", o, [o, tap], to: 0, over, .control, "a 0.0, c 8.0, e 16.0 | o 0.0 | bed 0.0, tap 12.0")
        timeline.select([])
        // The tap would come down on the end of the bed.
        _ = try await call("clip.move", ["id": .string(o.raw), "start": .number(6)])
        _ = await until { self.timeline.project.flatMap { self.clip($0, o)?.start } == s(6) }
        timeline.select([o, tap])
        if let d = HandDrag(self, clip: o) {
            d.move(to: s(1.4), .track(over), .control)
            check("the selection keeps its eight-second lead without pushing the bed away", told(timeline.shown) == "a 0.0, c 8.0, e 16.0 | o 2.0 | bed 0.0, tap 10.0", told(timeline.shown))
            d.cancel()
        }
        _ = handleKey("cmd+z")
        _ = await until { self.timeline.project?.tracks == start.tracks }
        await moved("a selection goes together when the main clip is grabbed", a, [a, o], to: 11, main, .control, "c 4.0, a 8.0, e 12.0 | o 10.0 | \(still)")
        // The title goes with its shot, though only the shots are picked.
        await moved("clips of the main track that lay apart go side by side", a, [a, e], to: 11, main, .control, "c 4.0, a 8.0, e 12.0 | o 10.0 | \(still)")
        await moved("covering, they keep their distance", a, [a, c], to: 1, main, [.control, .command], "a 1.0, c 9.0, e 16.0 | o 3.0 | \(still)")
        timeline.select([])
        // Back to three clips on the main track and one over them.
        for _ in 0..<8 where await currentProject()?.tracks != before.tracks {
            _ = handleKey("cmd+z")
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        _ = await until { let p = await self.currentProject(); return p?.tracks == before.tracks && self.timeline.project?.tracks == before.tracks }
        check("undo brings everything back", await currentProject()?.tracks == before.tracks, "")
    }

    /// Three clips on the main track and one over them, with nothing else around.
    func stage(_ asset: EntityID) async throws -> (main: EntityID, over: EntityID, a: EntityID, b: EntityID, c: EntityID, o: EntityID, start: Project)? {
        guard let old = await currentProject(), let main = old.tracks.first(where: { $0.kind == .main })?.id else { return nil }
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
        guard let start = await currentProject() else { return nil }
        _ = await until { self.timeline.project?.tracks == start.tracks }
        timeline.select([])
        timeline.pixelsPerSecond = 40
        timeline.scrollView?.contentView.scroll(to: .zero)
        return (main, over, a, b, c, o, start)
    }

    /// The self-test's part on what is dragged over the timeline.
    func testDrags(asset: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        let before = timelineSettings
        defer {
            try? runtime.editor.settings.update { $0.timeline = before }
            dragSettingsChanged()
        }
        try runtime.editor.settings.update { $0.timeline = .init() }
        guard let (main, over, a, b, c, o, start) = try await stage(asset), let file = try? start.asset(asset) else { return }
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
        /// All that can be seen of the tracks: the clips in order, with their
        /// start, length and part of the file. Pieces of a cut get new ids.
        func whole(_ p: Project?) -> [String] {
            (p?.tracks ?? []).map { t in "\(t.kind) " + t.clips.map { "\($0.asset.raw) \($0.start.ticks) \($0.duration.ticks) \($0.sourceStart.ticks) \($0.sourceDuration.ticks)" }.joined(separator: ", ") }
        }
        /// Lets go of what is held; the project must become what was shown just
        /// before, and one undo must bring back all of it.
        func result(_ name: String, _ d: HandDrag? = nil, _ want: (Project) -> Bool) async {
            let shown = whole(timeline.shown)
            d?.letGo()
            var now: Project?
            let ok = await until { now = await self.currentProject(); return now!.tracks != start.tracks && want(now!) }
            check(name, ok, told(now))
            _ = await until { self.timeline.plan == nil && self.timeline.project?.tracks == now?.tracks }
            if d != nil { check("  (\(name)) as shown before letting go", whole(now) == shown, "shown \(shown), now \(whole(now))") }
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
        check("clips glide over", timeline.clipGlide.isMoving || Accessibility.reduceMotion, "")
        d.cancel()
        check("they go back when it leaves", timeline.shown?.tracks == start.tracks && timeline.drop == nil, told(timeline.shown))
        d = HandDrag(self, urls: [video])
        d.move(to: s(7), .track(main))
        await result("over the second half of a clip it goes after it", d) { at($0, b) == 4 && at($0, c) == 8 + long.seconds }

        // A picture nobody has imported, over a clip that is in the way.
        d = HandDrag(self, urls: [png])
        d.move(to: s(2.2), .track(over))
        check("on another track the clip in the way moves", at(timeline.shown, o) > 2 && at(timeline.shown, b) == 4, told(timeline.shown))
        await result("a new file is added and placed in one step", d) { $0.media.count == start.media.count + 1 && at($0, o) > 2 && at($0, b) == 4 }

        try await testEarlyOverwrite(video, main, start, check)

        // Overwrite, by the switch and by ⌘.
        _ = try await call("ui.landing", ["mode": .string("overwrite")])
        check("the switch shows it", timelineBar.landing.mode == .overwrite, "")
        d = HandDrag(self, urls: [png])
        d.move(to: s(5), .track(main), .control)
        await result("Overwrite cuts away what it covers and moves nothing", d) { p in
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
        await result("⌥ goes in exactly there and splits the clip", d) { p in p.tracks.first?.clips.contains { $0.start == s(5) } == true && at(p, c) > 8 && p.tracks.first?.clips.count == 5 }

        // New tracks.
        d = HandDrag(self, urls: [png])
        d.move(to: s(1), .track(over))
        d.move(to: s(1), .above, .control)
        check("over the top a new track opens", timeline.openLanes == [.overlay] && timeline.plan?.note.contains("New track") == true, timeline.plan?.note ?? "")
        await result("dropping there makes the track and places the clip", d) { $0.tracks.count == start.tracks.count + 1 && $0.tracks.last?.clips.first?.start == s(1) }
        if let d = HandDrag(self, clip: o) {
            d.move(to: s(6), .above, .control)
            await result("a clip already here goes to a new track too", d) { $0.tracks.count == start.tracks.count + 1 && $0.tracks.last?.clips.first?.id == o && at($0, o) == 6 }
        }

        // Snapping: caught within 8 points, not with ⌃, not with snapping off.
        if let d = HandDrag(self, clip: o) {
            d.move(to: s(8.1), .track(over))
            check("a clip catches on an edge", timeline.plan?.snappedTo == s(8) && at(timeline.shown, o) == 8, "\(timeline.plan?.snappedTo?.seconds ?? -1)")
            d.move(to: s(8.1), .track(over), .control)
            check("⌃ lets it go", timeline.plan?.snappedTo == nil && abs(at(timeline.shown, o) - 8.1) < 0.04, "")
            _ = try await call("ui.snap", ["on": .bool(false)])
            d.move(to: s(8.1), .track(over))
            check("so does the button on the bar", timeline.plan?.snappedTo == nil && timelineBar.magnet.state == .off, "")
            _ = try await call("ui.snap", [:])
            d.cancel()
            check("a drag that is called off puts the clip back", timeline.shown?.tracks == start.tracks, told(timeline.shown))
        }
        // Escape, as a key event, also with the keys down that change a drag.
        for (name, keys) in [("Escape", NSEvent.ModifierFlags()), ("⌘ Escape", .command), ("⌥ Escape", .option), ("⌃ Escape", .control)] {
            guard let d = HandDrag(self, clip: o) else { continue }
            d.move(to: s(6), .track(over), keys)
            let moved = timeline.shown?.tracks != start.tracks
            press(53, "\u{1b}", keys)
            let gone = await until(1) { self.timeline.drag == nil && self.timeline.plan == nil }
            check("\(name) puts a clip back", moved && gone && timeline.shown?.tracks == start.tracks, "moved \(moved), \(told(timeline.shown))")
            if !gone { d.cancel() }
        }
        // Moving over an edge catches once and stays caught, also right on it.
        if let d = HandDrag(self, clip: o) {
            var caught: [Time?] = []
            for t in [7.9, 7.95, 8, 8.05, 8.1] { d.move(to: s(t), .track(over)); caught.append(timeline.plan?.snappedTo) }
            check("an edge holds a clip while it is moved over it", caught.allSatisfy { $0 == s(8) }, "\(caught.map { $0?.seconds ?? -1 })")
            d.cancel()
        }
        try await testRoom(main, over, asset, a, b, c, o, check)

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
        await result("the library splits Main at the playhead and moves the tail") { p in
            at(p, a) == 0 && at(p, b) == 4 + long.seconds && p.tracks[0].clips.contains { $0.start == s(3.5) && $0.duration == long }
        }
    }
}
