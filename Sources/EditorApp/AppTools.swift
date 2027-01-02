import AppKit
import EditorCore
import EditorKit
import MediaEngine
import Posting

/// Tools only the app has, for what the owner sees: the timeline's
/// selection and zoom, and a self-test that works the real window with
/// mouse and key events the way a person does (useful when nobody can
/// watch the screen).
extension MainWindowController {
    func appTools() -> [Tool] {
        let w = AppBox(value: self)
        return playbackTools() + footageTestTools() + [
            Tool("ui.state", .read, "What the person is looking at: the open project, the playhead, the clips they selected, the clip under the playhead, the part of the timeline in view, a range they marked and the place of the window they are in. Start here when they say \"this\" or \"here\".") { _, _ in
                await MainActor.run { w.value.uiState() }
            },
            Tool("ui.screenshot", .read, "A picture of the app window as it is on screen: the player's frame, the panels and the timeline. Works with the window covered or the display asleep.", [
                Parameter("window", .string, "Title of another open window of the app, or its start"),
                Parameter("path", .string, "Also save the PNG to this file"),
            ]) { _, args in
                let path = try args.string("path")
                let title = try args.string("window")
                return try MediaTools.imageResult(try await w.value.picture(of: title), time: nil, path: path)
            },
            Tool("ui.select", .manage, "Select clips on the timeline, as the owner would by clicking. An empty list clears. The color and effects panels then act on them.", [
                Parameter("ids", .array(.id), "Clip ids", required: true),
            ]) { _, args in
                let ids = (try args.strings("ids") ?? []).map { EntityID($0) }
                return await MainActor.run {
                    let t = w.value.timeline
                    t.select(ids)
                    return w.value.uiState()
                }
            },
            Tool("ui.zoom", .manage, "Zoom the timeline: fit the whole timeline, in or out, or to a number of pixels per second.", [
                Parameter("to", .oneOf(["fit", "in", "out"]), "fit, in or out"),
                Parameter("pixelsPerSecond", .number, "Exact zoom"),
            ]) { _, args in
                let to = try args.string("to"), pps = try args.double("pixelsPerSecond")
                return await MainActor.run {
                    let t = w.value.timeline
                    if let pps { t.pixelsPerSecond = CGFloat(pps) }
                    switch to {
                    case "fit": t.zoomToFit()
                    case "in": t.zoom(by: 1.5)
                    case "out": t.zoom(by: 1 / 1.5)
                    default: break
                    }
                    return w.value.uiState()
                }
            },
            Tool("ui.deleteRange", .write, "Delete the range marked on the timeline (I and O, or ⌥-drag on the ruler) from every unlocked track, closing the gap; or the given range.", [
                Parameter("start", .seconds, "Range start; default the marked range"),
                Parameter("end", .seconds, "Range end; default the marked range"),
            ]) { _, args in
                let given = (try args.time("start"), try args.time("end"))
                return try await w.value.deleteRange(given.0, given.1)
            },
            Tool("ui.loop", .manage, "Turn repeating on or off, as the loop button does: the marked range, else the selected clips, else the whole timeline. player.loop repeats any stretch.") { _, _ in
                await MainActor.run {
                    let p = w.value.runtime.player
                    if p.loop != nil { p.setLoop(nil) } else { p.setLoop(w.value.loopRange) }
                    return .object(["loop": p.loop.map { .object(["start": .number($0.start.seconds), "end": .number($0.end.seconds)]) } ?? .null])
                }
            },
            Tool("ui.addCard", .write, "Press Add shot in Plan. For a shot with details, use plan_add.") { _, _ in
                try await MainActor.run {
                    guard w.value.keyCounts("ui.addCard") else { throw EditorError.invalid("Open a project and go to Plan first") }
                    w.value.planPlace.addCard()
                    return .object(["requested": .bool(true)])
                }
            },
            Tool("ui.moveCard", .write, "Move the selected shot one place on the Plan board. For an exact position use plan_move.", [
                Parameter("by", .integer, "-1 for left or 1 for right", required: true),
            ]) { _, args in
                let by = try args.int("by") ?? 0
                return try await MainActor.run {
                    guard [-1, 1].contains(by), w.value.keyCounts("ui.moveCard"), w.value.planPlace.board.canMove(by) else {
                        throw EditorError.invalid("Select a shot on the Plan board that can move one place in this direction", parameter: "by")
                    }
                    w.value.planPlace.board.move(by)
                    return .object(["requested": .bool(true)])
                }
            },
            Tool("ui.place", .manage, "Go to one of the places of the window: plan (the cards and your notes), footage (cards and folders to import from), edit (the timeline), color, or share (export, posts, accounts). The playhead and the selection stay. It can also show or hide Edit's side panes and size the window. Answers with what is on the screen then, `window` its real size included.", [
                Parameter("place", .oneOf(PlaceName.allCases.map(\.rawValue)), "Place; default the one that is shown"),
                Parameter("tab", .string, "Part of it. edit: Media, Words, Comments, Clip, Effects. color: Grade, Accent. share: Export, Post, Queue, Sent, Accounts"),
                Parameter("library", .oneOf(["show", "hide", "toggle"]), "Edit's left pane"),
                Parameter("inspector", .oneOf(["show", "hide", "toggle"]), "Edit's right pane"),
                Parameter("width", .number, "Width of the window in points; no more than the screen has"),
                Parameter("height", .number, "Height of the window in points"),
                Parameter("fullScreen", .boolean, "Fill the screen, or go back to a window"),
            ]) { _, args in
                let asked = try args.string("place"), tab = try args.string("tab")
                func pane(_ k: String) throws -> String? {
                    guard let v = try args.string(k) else { return nil }
                    guard ["show", "hide", "toggle"].contains(v) else { throw EditorError.invalid("\(k) is one of show, hide, toggle", parameter: k) }
                    return v
                }
                let library = try pane("library"), inspector = try pane("inspector")
                let width = try args.double("width"), height = try args.double("height"), full = try args.bool("fullScreen")
                try await MainActor.run {
                    let me = w.value
                    let name = try asked.map { a in
                        guard let n = PlaceName(rawValue: a) else { throw EditorError.invalid("place is one of \(PlaceName.allCases.map(\.rawValue).joined(separator: ", "))", parameter: "place") }
                        return n
                    } ?? me.here
                    if asked == PlaceName.color.rawValue, me.project == nil { throw EditorError(.conflict, "Open or create a project before going to Color.") }
                    let names = me.places.first { $0.name == name }!.tabs
                    if let tab, !names.contains(tab) { throw EditorError.invalid(names.isEmpty ? "\(name.rawValue) has no tabs" : "tab is one of \(names.joined(separator: ", "))", parameter: "tab") }
                    try me.goAsked(name, tab)
                    if let library { me.editPlace.show(library: library == "toggle" ? !me.editPlace.showsLibrary : library == "show") }
                    if let inspector { me.editPlace.show(inspector: inspector == "toggle" ? !me.editPlace.showsInspector : inspector == "show") }
                }
                if let full { await w.value.fill(full) }
                return try await MainActor.run {
                    let me = w.value
                    if width != nil || height != nil {
                        guard !me.fullScreen else { throw EditorError(.conflict, "the window fills the screen. Give fullScreen false too to size it") }
                        me.resize(width: width.map { CGFloat($0) }, height: height.map { CGFloat($0) })
                    }
                    return me.uiState()
                }
            },
            Tool("ui.panel", .manage, "Bring a panel to the front, in the place it is in. Clip holds the controls of a selected layer. ui.place goes to a place.", [
                Parameter("panel", .oneOf(MainWindowController.tabLabels), "Panel", required: true),
                Parameter("tab", .oneOf(InspectorView.tabLabels + ["Cards", "Comments"]), "Tab of the Color panel, or Cards or Comments of the Plan panel"),
                Parameter("card", .id, "Card of the plan to open"),
            ]) { _, args in
                let name = try args.requiredString("panel")
                guard MainWindowController.tabLabels.contains(name) else { throw EditorError.invalid("panel is one of \(MainWindowController.tabLabels.joined(separator: ", "))", parameter: "panel") }
                let tab = try args.string("tab"), card = try args.string("card").map { EntityID($0) }
                return try await MainActor.run {
                    try w.value.askable()
                    if name == "Plan", tab == "Comments", card == nil { w.value.showComment(nil); return w.value.uiState() }
                    w.value.showTab(name)
                    if let card { w.value.planPanel.show(card: card) } else if tab == "Cards" { w.value.planPanel.show(card: nil) }
                    else if let tab, tab != "Comments" { w.value.inspector.showTab(tab) }
                    return w.value.uiState()
                }
            },
            Tool("ui.footage", .manage, "Go to Footage, which shows a card or folder with pictures of its clips, for the person to choose what to import. Without a path it shows the first card. With `media` it shows files of the project instead: selected, and with `play` the first one large and playing, to show the person a take.", [
                Parameter("path", .string, "Card or folder"),
                Parameter("on", .string, "Another Mac (mac.set) it is on"),
                Parameter("media", .array(.id), "Files of the project to select"),
                Parameter("play", .boolean, "Play the first of `media`. Refused while the person types there, or answers a question"),
            ]) { _, args in
                let path = try args.string("path"), mac = try args.string("on")
                let media = (try args.strings("media") ?? []).map { EntityID($0) }, play = try args.bool("play") ?? false
                return try await MainActor.run {
                    let me = w.value
                    for id in media { _ = try me.project?.asset(id) }
                    // The files take the search, the selection and the keyboard, in Footage as on the way there.
                    try me.leaveTyping()
                    // Before going there: a refusal leaves the window as it is.
                    let card = me.footagePlace.card
                    try card.free()
                    try me.goAsked(.footage, nil)
                    if !media.isEmpty {
                        let playing = try card.show(media, play: play)
                        var out: [String: JSONValue] = ["place": .string(me.here.rawValue), "playing": .bool(playing),
                                                        "selected": .array(media.filter(card.browser.grid.picked.contains).map { .string($0.raw) })]
                        if play, !playing, let name = me.project?.media.first(where: { $0.id == media.first })?.name { out["why"] = .string("\(name) is not on this Mac. footage_find looks for it") }
                        return .object(out)
                    }
                    if let path { me.footagePlace.card.open(.init(title: (path as NSString).lastPathComponent, path: path, mac: mac, symbol: mac == nil ? "folder" : "desktopcomputer")) }
                    else { me.footagePlace.card.firstCard() }
                    return .object(["place": .string(me.here.rawValue), "path": me.footagePlace.card.place.map { .string($0.path) } ?? .null])
                }
            },
            Tool("ui.window", .manage, "Open something of the app for the person: history (every change, and going back to one), project (its name, size and frame rate), agent (what you do, and how to connect), settings, keys, shortcuts, notes (what agents wrote down, in Plan) or accounts (where the person signs in to YouTube, Instagram and TikTok, in Share).", [
                Parameter("window", .oneOf(["history", "project", "agent", "settings", "keys", "shortcuts", "notes", "accounts"]), "What to open", required: true),
            ]) { _, args in
                let name = try args.requiredString("window")
                return try await MainActor.run {
                    guard let app = NSApp.delegate as? AppDelegate else { return .null }
                    let me = w.value
                    try me.askable()
                    switch name {
                    case "history": app.showHistory(nil)
                    case "project": app.projectSettings(nil)
                    case "agent": me.agentPopup.open(at: me.rail.foot.agent, .maxX)
                    case "settings": app.showSettings(keys: false)
                    case "keys": app.showSettings(keys: true)
                    case "shortcuts": app.showShortcuts(nil)
                    case "notes": app.showNotes(nil)
                    case "accounts": app.showAccounts(nil)
                    default: throw EditorError.invalid("window is one of history, project, agent, settings, keys, shortcuts, notes, accounts", parameter: "window")
                    }
                    let isOpen = switch name {
                    case "history": me.historyPopup.isShown
                    case "project": me.projectPopup.isShown
                    case "agent": me.agentPopup.isShown
                    case "shortcuts": app.shortcutsWindow?.window?.isVisible == true
                    case "notes": me.here == .plan && me.planPlace.tab == "Agent notes"
                    case "accounts": me.here == .share && me.sharePlace.tab == "Accounts"
                    default: app.settingsWindow?.window?.isVisible == true
                    }
                    guard isOpen else { throw EditorError(.conflict, "\(name) did not open; \(me.stays)") }
                    return .object(["window": .string(name), "place": .string(me.here.rawValue), "tab": me.place.tab.isEmpty ? .null : .string(me.place.tab)])
                }
            },
            Tool("ui.post", .manage, "Show the person a draft from post_prepare under Share, or the posts themselves. They look at account, video, caption and privacy, and send it, or tell you to (post_send). Answers with the post that is on the screen then.", [
                Parameter("id", .string, "Post id"),
                Parameter("queue", .boolean, "Show the queue, where they send several with one click"),
            ]) { _, args in
                let id = try args.string("id"), queue = try args.bool("queue") ?? false
                return try await MainActor.run {
                    guard let app = NSApp.delegate as? AppDelegate else { return .null }
                    let me = w.value
                    try me.askable()
                    if let id { _ = try app.posting.poster.book.post(id); app.posting.open(id) } else if queue { app.posting.openQueue() }
                    app.showPost(nil)
                    if let aside = app.posting.aside { throw PostModel.undecided(aside) }
                    guard me.here == .share, id == nil || app.posting.inView == id, !queue || id != nil || app.posting.showsQueue else {
                        throw EditorError(.conflict, "\(id ?? "the queue") is not shown; \(me.stays)")
                    }
                    return .object(["place": .string(me.here.rawValue), "tab": .string(me.sharePlace.tab), "post": me.sharePlace.showsPosts ? app.posting.inView.map { .string($0) } ?? .null : .null])
                }
            },
            PostTools.send((NSApp.delegate as! AppDelegate).posting.poster) { ids in
                try await MainActor.run {
                    guard let posting = (NSApp.delegate as? AppDelegate)?.posting else { return }
                    posting.flush()
                    if let id = posting.aside, ids.contains(id) { throw PostModel.undecided(id) }
                }
            } after: { posts, who in
                await MainActor.run { for p in posts { Notices.posted(p, by: who) } }
            },
            Tool("ui.comment", .manage, "Ask the person for a comment on the playhead or the marked range, as Timeline › Comment does. To write one yourself use comment_add.") { _, _ in
                await MainActor.run { DispatchQueue.main.async { w.value.askForComment() }; return .object(["asked": .bool(true)]) }
            },
            Tool("ui.editCode", .manage, "Open the window with a layer's source for the person to read and change.", [
                Parameter("id", .id, "Layer id", required: true),
            ]) { _, args in
                let id = EntityID(try args.requiredString("id"))
                return try await MainActor.run {
                    guard w.value.project?.media.first(where: { $0.id == id })?.layer?.isNative == false else { throw EditorError(.notFound, "no layer with source \(id); see layer.list") }
                    w.value.editCode(id)
                    return .object(["open": w.value.codeWindows[id]?.window?.isVisible == true ? .string(id.raw) : .null])
                }
            },
            Tool("ui.guide", .manage, "Show over the player what a crop keeps: 3:4 is what a profile grid shows of a post, 4:5 a feed post, 1:1 a square. Only on screen, never in the export.", [
                Parameter("aspect", .oneOf(Guide.allCases.map(\.rawValue)), "3:4, 4:5, 1:1 or none", required: true),
            ]) { _, args in
                let a = try args.requiredString("aspect")
                guard let g = Guide(rawValue: a) else { throw EditorError.invalid("aspect is 3:4, 4:5, 1:1 or none", parameter: "aspect") }
                return await MainActor.run { w.value.setGuide(g); return .object(["guide": .string(w.value.playerView.guide.rawValue)]) }
            },
            Tool("ui.key", .manage, "Press a shortcut in the app as the owner would (for example cmd+b, q, w, space, home, end, up, down); it acts on the timeline's selection and playhead.", [
                Parameter("key", .string, "Key with modifiers, for example cmd+shift+z", required: true),
            ]) { _, args in
                let k = try args.requiredString("key")
                let handled = await MainActor.run { w.value.handleKey(k) }
                guard handled else {
                    let known = await MainActor.run { w.value.runtime.keymap.current.bindings.contains { Keymap.normalize($0.key) == Keymap.normalize(k) } ? w.value.here.title : nil }
                    if let known { throw EditorError.invalid("\(k) does nothing in \(known); go to edit with ui_place first", parameter: "key") }
                    throw EditorError.invalid("no shortcut \(k); see keymap.get", parameter: "key")
                }
                try await Task.sleep(nanoseconds: 300_000_000)
                return await MainActor.run { w.value.uiState() }
            },
            Tool("ui.menus", .read, "The app's menu bar: every menu's titles and keys, and whether each item is enabled and checked right now.") { _, _ in
                await MainActor.run {
                    let menus = (NSApp.delegate as? AppDelegate)?.menuSnapshot() ?? []
                    return .object(["menus": .array(menus)])
                }
            },
            Tool("ui.selfTest", .manage, "Work the app window like a person, on a scratch project made from the given video: clicks, drags and trims on the timeline, snapping, scrubbing, every shortcut (play, steps, jumps, split, delete to edge, delete, undo, redo), the color, effect and transform sliders and the Accent panel. Reports each check. The open project is closed first and opened again at the end.", [
                Parameter("media", .string, "A video file to build the scratch project from", required: true),
            ]) { _, args in
                let path = (try args.requiredString("media") as NSString).expandingTildeInPath
                // The test works the window as a person does.
                return await EditContext.$current.withValue(EditContext(author: .person)) { await w.value.selfTest(media: path) }
            },
        ] + debugTestTools()
    }

    /// Going elsewhere is refused while the person answers a question.
    func askable() throws {
        guard window?.attachedSheet == nil else { throw EditorError(.conflict, "the person is answering a question over the window. Wait until they have") }
    }

    /// An agent never takes the keyboard, the search, the selection or the quiet from a person who
    /// types or has the palette open. A window that is not in front has nobody at it.
    private func leaveTyping() throws {
        guard EditContext.current.author.kind == .agent else { return }
        try askable()
        if NSApp.isActive, window?.isKeyWindow == true, palette != nil || (window as? EditorWindow)?.typing == true {
            throw EditorError(.conflict, "Nothing was shown: the person is typing or has the palette open. Wait until they are done, then try again.")
        }
    }

    fileprivate func goAsked(_ name: PlaceName, _ tab: String?) throws {
        if name != here || (tab != nil && tab != place.tab) { try askable() }
        if name == .footage, here != name { try leaveTyping() }
        go(to: name, tab: tab)
        guard here == name, tab == nil || place.tab == tab else { throw EditorError(.conflict, stays) }
    }

    /// Why the window did not go where it was asked to, for an agent.
    fileprivate var stays: String {
        let why = (NSApp.delegate as? AppDelegate)?.posting.trouble.map { ": the draft the person has open cannot be saved (\($0))" } ?? ""
        return "the window stays in \(here.rawValue)\(place.tab.isEmpty ? "" : ", \(place.tab)")\(why)"
    }

    func uiState() -> JSONValue {
        let t = timeline
        func span(_ a: Time, _ b: Time) -> JSONValue { .object(["start": .number(a.seconds), "end": .number(b.seconds)]) }
        func detail(_ c: Clip, on track: Track) -> JSONValue {
            .object(["id": .string(c.id.raw), "track": .string(track.id.raw), "kind": .string(track.kind.rawValue),
                     "name": .string((try? project?.asset(c.asset).name) ?? c.asset.raw),
                     "start": .number(c.start.seconds), "end": .number(c.end.seconds)])
        }
        let tracks = project?.tracks ?? []
        let playhead = t.pendingSeek ?? t.playhead
        return .object([
            "project": project.map { .string($0.name) } ?? .null,
            "path": project == nil ? .null : window?.representedURL.map { .string($0.path) } ?? .null,
            "revision": project == nil ? .null : .number(Double(revision)),
            "playhead": .number(playhead.seconds),
            "playing": .bool(runtime.player.isPlaying),
            "selection": .array(t.selection.sorted().map { .string($0.raw) }),
            "selectedClips": .array(tracks.flatMap { track in track.clips.filter { t.selection.contains($0.id) }.map { detail($0, on: track) } }),
            // Top picture first, sound last.
            "underPlayhead": .array((tracks.filter { $0.kind != .audio }.reversed() + tracks.filter { $0.kind == .audio }).compactMap { track in
                track.clipIndex(containing: playhead).map { detail(track.clips[$0], on: track) }
            }),
            "visible": project == nil ? .null : span(t.visibleTimes.start, t.visibleTimes.end),
            "markedRange": t.markedRange.map { span($0.start, $0.end) } ?? .null,
            "pixelsPerSecond": .number(Double(t.pixelsPerSecond)),
            "guide": .string(playerView.guide.rawValue),
            "loop": runtime.player.loop.map { span($0.start, $0.end) } ?? .null,
            "version": project?.versions.first { $0.id == project?.version }.map { .object(["id": .string($0.id.raw), "name": .string($0.name)]) } ?? .null,
            "place": .string(here.rawValue),
            "tab": place.tab.isEmpty ? .null : .string(place.tab),
            "panes": here == .edit ? .object(["library": .bool(editPlace.showsLibrary), "inspector": .bool(editPlace.showsInspector)]) : .null,
            "post": here == .share && sharePlace.showsPosts ? (NSApp.delegate as? AppDelegate)?.posting.inView.map { .string($0) } ?? .null : .null,
            "window": window.map { .object(["width": .number(Double($0.frame.width)), "height": .number(Double($0.frame.height)), "fullScreen": .bool(fullScreen)]) } ?? .null,
            "panel": panelName.map { .string($0) } ?? .null,
            "openCard": here == .plan ? planPanel.open.map { .string($0.raw) } ?? .null : .null,
            "panelsActOn": .array(lastPanelTarget.map { .string($0.raw) }),
        ])
    }

    /// The window as the screen shows it, asked of the window server. The
    /// call is no longer in the SDK (its successor needs the screen recording
    /// permission even for a program's own window), so it is looked up; nil
    /// when it is gone or the window is not on a display.
    func windowServerPicture(_ w: NSWindow?) -> CGImage? {
        typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let w, w.isVisible, !w.isMiniaturized,
              let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let only = CGWindowListOption.optionIncludingWindow.rawValue, noShadow = CGWindowImageOption.boundsIgnoreFraming.rawValue
        return unsafeBitCast(f, to: Create.self)(.null, only, UInt32(w.windowNumber), noShadow)?.takeRetainedValue()
    }

    /// The window drawn into an image. The player's picture comes from another
    /// process and stays black that way, so the frame at the playhead is drawn in.
    func picture(of title: String? = nil) async throws -> CGImage {
        if let title {
            let open = NSApp.windows.filter { $0.isVisible && !$0.title.isEmpty }
            guard let image = windowServerPicture(open.first { $0.title.hasPrefix(title) }) else {
                throw EditorError(.notFound, "no window \"\(title)\"; open: \(open.map(\.title).joined(separator: ", "))")
            }
            return image
        }
        guard let content = window?.contentView, let frameView = content.superview,
              let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else {
            throw EditorError(.io, "the app has no window to draw")
        }
        if let image = windowServerPicture(window), let baseWin = window {
            let overlays = ([baseWin.attachedSheet].compactMap { $0 } + (baseWin.childWindows ?? []))
                .filter { $0.isVisible && !$0.isMiniaturized && $0.windowNumber != baseWin.windowNumber }
            guard !overlays.isEmpty,
                  let ctx = CGContext(
                      data: nil,
                      width: image.width,
                      height: image.height,
                      bitsPerComponent: 8,
                      bytesPerRow: 0,
                      space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return image }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let scaleX = CGFloat(image.width) / max(1, baseWin.frame.width)
            let scaleY = CGFloat(image.height) / max(1, baseWin.frame.height)
            for child in overlays {
                guard let childImage = windowServerPicture(child) else { continue }
                let dx = (child.frame.minX - baseWin.frame.minX) * scaleX
                let dy = (child.frame.minY - baseWin.frame.minY) * scaleY
                let w = child.frame.width * scaleX
                let h = child.frame.height * scaleY
                ctx.draw(childImage, in: CGRect(x: dx, y: dy, width: w, height: h))
            }
            return ctx.makeImage() ?? image
        }
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        if playerView.window != nil, let built = runtime.player.built, project != nil, built.duration > .zero,
           let frame = try? await FrameCapture.timelineFrame(built, at: runtime.player.currentTime, maxWidth: 1920),
           let context = NSGraphicsContext(bitmapImageRep: rep) {
            let area = playerView.convert(playerView.bounds, to: frameView)
            let scale = min(area.width / CGFloat(frame.width), area.height / CGFloat(frame.height))
            let size = CGSize(width: CGFloat(frame.width) * scale, height: CGFloat(frame.height) * scale)
            var rect = CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)
            if frameView.isFlipped { rect.origin.y = frameView.bounds.height - rect.maxY }
            context.cgContext.draw(frame, in: rect)
            context.flushGraphics()
        }
        guard let image = rep.cgImage else { throw EditorError(.io, "the window could not be drawn") }
        return image
    }

    // MARK: self-test

    func call(_ name: String, _ args: [String: JSONValue]) async throws -> JSONValue {
        guard let tool = runtime.tool(name) ?? uiTools.first(where: { $0.name == name }) else { throw EditorError(.notFound, "no tool \(name)") }
        await beforeTool?()
        return try await tool.call(runtime.editor, arguments: .object(args))
    }

    func currentProject() async -> Project? { await runtime.editor.session?.project }

    /// Waits until `ok` holds (the window follows the session a moment later).
    func until(_ seconds: Double = 3, _ ok: () async -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            if await ok() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        } while Date() < end
        return await ok()
    }

    func mouse(_ type: NSEvent.EventType, _ p: NSPoint, _ flags: NSEvent.ModifierFlags = [], clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: timeline.convert(p, to: nil), modifierFlags: flags,
                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0,
                           context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }

    func drag(_ a: NSPoint, _ b: NSPoint, _ flags: NSEvent.ModifierFlags = []) {
        timeline.mouseDown(with: mouse(.leftMouseDown, a, flags))
        for k in 1...6 {
            let f = CGFloat(k) / 6
            timeline.mouseDragged(with: mouse(.leftMouseDragged, NSPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f), flags))
        }
        timeline.mouseUp(with: mouse(.leftMouseUp, b, flags))
    }

    func clip(_ p: Project?, _ id: EntityID) -> Clip? {
        p?.tracks.lazy.flatMap(\.clips).first { $0.id == id }
    }

    func selfTest(media path: String) async -> JSONValue {
        var results: [JSONValue] = []
        let began = ContinuousClock.now
        // The app's log says how far it came, should it not come back.
        func log(_ line: String) { FileHandle.standardError.write(Data("\(line)\n".utf8)) }
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            results.append(.object(["check": .string(name), "ok": .bool(ok), "detail": .string(detail)]))
            log("\(ok ? "ok" : "FAIL") \(name)")
        }
        func step(_ what: String) { log("self-test: \(what) after \((ContinuousClock.now - began).components.seconds) s") }
        runtime.keymap.lend(.capcut)
        defer { runtime.keymap.lend(nil) }
        let previous = await runtime.editor.session?.url, wasAt = (here, place.tab)
        go(to: .edit, tab: "Clip")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-uitest-\(UUID().uuidString).bombilla")
        do {
            if previous != nil { _ = try await call("project.close", [:]) }
            try await testWelcome(path) { check($0, $1, $2) }
            _ = try await call("project.create", ["path": .string(dir.path), "name": .string("ui self-test"),
                                                  "width": .number(1080), "height": .number(1920), "frameRate": .number(30)])
            _ = await until { self.project?.name == "ui self-test" }
            check("an empty cut cannot be exported or saved as a frame", !sharePlace.form.hasCut && !sharePlace.form.ready)
            await historyList.reload()
            historyList.layoutSubtreeIfNeeded()
            check("Empty History fits its message without a Redo hint", historyList.rows.isEmpty && historyList.note.isHidden
                  && historyList.fittingSize.height <= 120, "\(historyList.fittingSize)")
            let imported = try await call("media.import", ["paths": .array([.string(path)])])
            guard let asset = imported["added"]?.arrayValue?.first?["id"]?.stringValue else { throw EditorError.invalid("the video did not import") }
            guard let p0 = await currentProject(), let main = p0.tracks.first?.id else { throw EditorError.invalid("no project") }
            // The clips below read up to 33 s into the file.
            let length = p0.media.first { $0.id.raw == asset }?.info.duration.seconds ?? 0
            guard length >= 34 else {
                throw EditorError.invalid("the self-test needs a video of at least 34 s; this one is \((length * 10).rounded() / 10) s", parameter: "media")
            }
            func add(_ track: EntityID, _ start: Double, _ src: Double, _ len: Double) async throws -> EntityID {
                let r = try await call("clip.add", ["asset": .string(asset), "track": .string(track.raw), "start": .number(start),
                                                    "sourceStart": .number(src), "sourceDuration": .number(len)])
                return EntityID(r["applied"]?.arrayValue?.first?["args"]?["id"]?.stringValue ?? "")
            }
            let c1 = try await add(main, 0, 10, 4), c2 = try await add(main, 4, 20, 4)
            let ovR = try await call("track.add", ["kind": .string("overlay"), "name": .string("Over")])
            let ov = EntityID(ovR["applied"]?.arrayValue?.first?["args"]?["id"]?.stringValue ?? "")
            let o1 = try await add(ov, 10, 30, 3)
            _ = await until { self.project?.tracks.count == 2 && self.project?.tracks.last?.clips.count == 1 }
            if let project { try await testCardReaders(project, in: dir, check) }
            try await testPalette { check($0, $1, $2) }
            try await testShuttle { check($0, $1, $2) }
            timeline.pixelsPerSecond = 60
            timeline.scrollView?.contentView.scroll(to: .zero)
            let pps = Double(timeline.pixelsPerSecond)
            let frame = 1.0 / 30
            func rev() async -> Int { await runtime.editor.session?.revision ?? -1 }

            // Clicks select and never move.
            var r0 = await rev()
            if let p = timeline.point(at: Time(seconds: 2), track: main) {
                timeline.mouseDown(with: mouse(.leftMouseDown, p)); timeline.mouseUp(with: mouse(.leftMouseUp, p))
            }
            check("click selects a clip", timeline.selection == [c1], "\(timeline.selection)")
            if let p = timeline.point(at: Time(seconds: 2), track: main) { drag(p, NSPoint(x: p.x + 2, y: p.y + 1)) }
            try? await Task.sleep(nanoseconds: 400_000_000)
            check("a click with 2 px of jitter moves nothing", await rev() == r0, "revision \(r0) -> \(await rev())")

            // Move, snap, trim.
            if let p = timeline.point(at: Time(seconds: 11.5), track: ov) { drag(p, NSPoint(x: p.x + pps, y: p.y)) }
            var ok = await until { abs((self.clip(await self.currentProject(), o1)?.start.seconds ?? 0) - 11) < frame * 1.5 }
            check("drag moves a clip by one second", ok, "start \(clip(await currentProject(), o1)?.start.seconds ?? -1)")
            if let p = timeline.point(at: Time(seconds: 12.5), track: ov) {   // its start (11) to 3 px after 8 s
                drag(p, NSPoint(x: p.x - (11 - 8) * pps + 3, y: p.y))
            }
            ok = await until { self.clip(await self.currentProject(), o1)?.start == Time(seconds: 8) }
            check("a moved clip snaps to the edge of another", ok, "start \(clip(await currentProject(), o1)?.start.seconds ?? -1)")
            if let c = clip(await currentProject(), o1), let p = timeline.point(at: c.end, track: ov) {
                drag(NSPoint(x: p.x - 2, y: p.y), NSPoint(x: p.x - 2 - pps, y: p.y))
            }
            ok = await until { abs((self.clip(await self.currentProject(), o1)?.end.seconds ?? 0) - 10) < frame * 1.5 }
            check("dragging an end edge trims", ok, "end \(clip(await currentProject(), o1)?.end.seconds ?? -1)")
            // The main track: the rest follows an edge, clips change places, and
            // the window shows it all before anything is applied.
            func mainClips() async -> [Clip] { await currentProject()?.tracks.first?.clips ?? [] }
            func layout(_ cs: [Clip]) -> String { cs.map { "\($0.id.raw.suffix(4)) \($0.start.seconds)-\($0.end.seconds)" }.joined(separator: ", ") }
            func undoLast() async {
                let r = await rev()
                _ = handleKey("cmd+z")
                _ = await until { await rev() > r }
                _ = await until { self.revision > r }
            }
            func edgeDrag(_ at: Double, _ dx: CGFloat, by seconds: Double, _ flags: NSEvent.ModifierFlags = []) {
                guard let p = timeline.point(at: Time(seconds: at), track: main) else { return }
                drag(NSPoint(x: p.x + dx, y: p.y), NSPoint(x: p.x + dx + seconds * pps, y: p.y), flags)
            }
            if let p = timeline.point(at: Time(seconds: 4), track: main) {
                r0 = await rev()
                let a = NSPoint(x: p.x - 2, y: p.y)
                timeline.mouseDown(with: mouse(.leftMouseDown, a))
                for k in 1...6 { timeline.mouseDragged(with: mouse(.leftMouseDragged, NSPoint(x: a.x + CGFloat(k) * pps / 6, y: a.y))) }
                let live = timeline.shown?.tracks.first?.clips ?? []
                let picture = await until(4) { self.previewShown }
                let same = await rev() == r0
                check("while an edge is dragged the timeline shows the result and the player its frame, and nothing is applied",
                      live.count == 2 && live[0].end == Time(seconds: 5) && live[1].start == Time(seconds: 5) && picture && same,
                      "\(layout(live)), picture \(picture), unchanged \(same)")
                let cancelled = timeline.cancelDrag()
                timeline.mouseUp(with: mouse(.leftMouseUp, a))
                try? await Task.sleep(nanoseconds: 200_000_000)
                let still = await rev() == r0
                check("Escape cancels a drag", cancelled && still && timeline.shown == project)
            }
            if let c = clip(project, c1), let p = timeline.point(at: c.end, track: main) {
                clearStills()
                var next: HandDrag?
                // Hold the first capture until the next drag has asked for its frame.
                previewEdge(of: c, .end, by: Time(seconds: -1)) { built, time, width in
                    let image = try await FrameCapture.timelineFrame(built, at: time, maxWidth: width)
                    self.endTimelineFrame()
                    next = HandDrag(self, at: NSPoint(x: p.x - 2, y: p.y))
                    next?.go(by: pps, 0)
                    return image
                }
                let picture = await until(4) { self.previewShown && self.playerView.stillImage != nil }
                check("a second edge drag gets its frame when the first capture finishes late", next != nil && picture)
                next?.cancel()
                clearStills()

                // End one request before its task gets a turn on the main actor.
                let side = TwoUp.Side(clip: c, title: "Clip")
                twoUp.show(side, side)
                twoUp.stop()
                twoUp.show(side, side)
                ok = await until(4) { self.playerView.showsPair && self.playerView.pair.shown.allSatisfy { $0 != nil } }
                check("a new pair shows even when the previous drag ended before its first frame", ok)
                clearStills()
                filmStill.show(.zero)
                filmStill.stop()
                filmStill.show(Time(seconds: 1))
                ok = await until(4) { self.previewShown && self.playerView.stillImage != nil }
                check("the blade shows its frame after a cancelled hover", ok)
                clearStills()
            }
            edgeDrag(4, -2, by: 1)
            ok = await until { let m = await mainClips(); return m.count == 2 && m[0].end == Time(seconds: 5) && m[1].start == Time(seconds: 5) && m[1].end == Time(seconds: 9) }
            check("pulling a clip's end past the cut shows more of it and pushes the rest", ok, layout(await mainClips()))
            await undoLast()
            edgeDrag(4, 2, by: -1)
            ok = await until { let m = await mainClips(); return m.count == 2 && m[1].start == Time(seconds: 4) && m[1].end == Time(seconds: 9) && m[1].sourceStart == Time(seconds: 19) }
            check("pulling a clip's start back shows what came before", ok, layout(await mainClips()))
            await undoLast()
            edgeDrag(4, -2, by: 1, .command)
            ok = await until { let m = await mainClips(); return m.count == 2 && m[0].end == Time(seconds: 5) && m[1].start == Time(seconds: 5) && m[1].end == Time(seconds: 8) }
            check("⌘ moves the cut between two clips", ok, layout(await mainClips()))
            await undoLast()
            if let p = timeline.point(at: Time(seconds: 1), track: main) { drag(p, NSPoint(x: p.x + 6 * pps, y: p.y)) }
            ok = await until { let m = await mainClips(); return m.map(\.id) == [c2, c1] && m[1].start == Time(seconds: 4) }
            check("dragging a clip past another swaps them, with no gap", ok, layout(await mainClips()))
            await undoLast()
            _ = await until { self.timeline.project?.tracks.first?.clips.map(\.id) == [c1, c2] }

            // An agent's edits: marked on the timeline, taken back together.
            let agent = EditContext(author: Author(kind: .agent, name: "self-test", id: "self-test"))
            r0 = await rev()
            try await EditContext.$current.withValue(agent) {
                _ = try await call("edit.begin", ["title": .string("shorter")])
                _ = try await call("clip.trim", ["id": .string(c1.raw), "edge": .string("end"), "by": .number(-1), "mode": .string("ripple")])
                _ = try await call("clip.setAudio", ["ids": .array([.string(c1.raw)]), "gainDB": .number(-3)])
            }
            ok = await until { self.timeline.highlight == [c1] && !self.agentPill.isHidden }
            check("an agent's edits are marked, and only the clips it changed", ok, "\(timeline.highlight), \(agentRun.map(AgentPill.describe) ?? "no run")")
            await undoLast()
            ok = await until { let m = await mainClips(); return m.first?.duration == Time(seconds: 4) && m.first?.gainDB == 0 && self.agentPill.isHidden && self.timeline.highlight.isEmpty }
            check("one undo takes back everything the agent did", ok, layout(await mainClips()))

            // The person's drag, an agent's edit, a drag again: undo goes back through them in that order.
            var states = [await mainClips()]
            edgeDrag(4, -2, by: 1)
            _ = await until { await mainClips() != states[0] && self.timeline.project?.tracks.first?.clips.first?.end == Time(seconds: 5) }
            states.append(await mainClips())
            try await EditContext.$current.withValue(agent) {
                _ = try await call("clip.trim", ["id": .string(c2.raw), "edge": .string("end"), "by": .number(-2), "mode": .string("ripple")])
            }
            _ = await until { self.timeline.highlight == [c2] }
            states.append(await mainClips())
            edgeDrag(5, -2, by: -2)
            _ = await until { await mainClips() != states[2] && self.timeline.project?.tracks.first?.clips.first?.end == Time(seconds: 3) }
            let edits = await rev() - r0
            var inOrder = true
            for want in states.reversed() {
                await undoLast()
                inOrder = await mainClips() == want && inOrder
            }
            check("hand and agent edits undo in the order they were made", inOrder && edits >= 3, layout(await mainClips()))

            // Scrubbing and every shortcut.
            if let p = timeline.point(at: Time(seconds: 2.5), track: main) { drag(NSPoint(x: p.x, y: timeline.rulerY), NSPoint(x: p.x, y: timeline.rulerY)) }
            ok = await until { abs(self.runtime.player.currentTime.seconds - 2.5) < frame * 1.5 }
            check("a click on the ruler moves the playhead", ok, "player at \(runtime.player.currentTime.seconds)")
            func key(_ k: String, expect: @escaping () async -> Bool, _ name: String) async {
                let handled = handleKey(k)
                let good = await until(3, expect)
                check("\(k): \(name)", handled && good, "player \(runtime.player.currentTime.seconds), playing \(runtime.player.isPlaying)")
            }
            let duration = await currentProject()?.duration.seconds ?? 0
            await key("home", expect: { self.runtime.player.currentTime.seconds == 0 }, "jump to the start")
            await key("end", expect: { abs(self.runtime.player.currentTime.seconds - duration) < 2 * frame }, "jump to the end")
            await key("home", expect: { self.runtime.player.currentTime.seconds == 0 }, "jump to the start again")
            await key("down", expect: { abs(self.runtime.player.currentTime.seconds - 4) < frame / 2 }, "next edit")
            await key("up", expect: { self.runtime.player.currentTime.seconds < frame / 2 }, "previous edit")
            await key("right", expect: { abs(self.runtime.player.currentTime.seconds - frame) < frame / 2 }, "one frame on")
            await key("shift+right", expect: { abs(self.runtime.player.currentTime.seconds - 11 * frame) < frame / 2 }, "ten frames on")
            await key("left", expect: { abs(self.runtime.player.currentTime.seconds - 10 * frame) < frame / 2 }, "one frame back")
            await key("space", expect: { self.runtime.player.isPlaying }, "play")
            await key("space", expect: { !self.runtime.player.isPlaying }, "pause")
            _ = try await call("player.seek", ["time": .number(9)])
            _ = await until { abs(self.runtime.player.currentTime.seconds - 9) < frame }
            timeline.select([o1])
            await key("cmd+b", expect: { await self.currentProject()?.tracks.last?.clips.count == 2 }, "split the selected clip's track")
            check("cmd+b leaves the main track alone", await currentProject()?.tracks.first?.clips.count == 2)
            await key("cmd+z", expect: { await self.currentProject()?.tracks.last?.clips.count == 1 }, "undo")
            await key("cmd+shift+z", expect: { await self.currentProject()?.tracks.last?.clips.count == 2 }, "redo")
            if let second = await currentProject()?.tracks.last?.clips.last?.id {
                timeline.select([second])
                await key("delete", expect: { await self.currentProject()?.tracks.last?.clips.count == 1 }, "delete the selection")
            }
            _ = try await call("player.seek", ["time": .number(2)])
            _ = await until { abs(self.runtime.player.currentTime.seconds - 2) < frame }
            timeline.select([])
            let before = await currentProject()?.tracks.first?.end.seconds ?? 0
            await key("w", expect: { abs((await self.currentProject()?.tracks.first?.end.seconds ?? 0) - (before - 2)) < frame }, "delete to the clip's end")
            await key("q", expect: { abs((await self.currentProject()?.tracks.first?.end.seconds ?? 0) - (before - 4)) < frame }, "delete to the clip's start")

            // Sliders in the panels act on the selected clip.
            let first = await currentProject()?.tracks.first?.clips.first?.id ?? c1
            timeline.select([first])
            _ = await until { self.lastPanelTarget == [first] }
            func slider(_ id: String, in view: NSView) -> CommitSlider? {
                // Sliders in tabs that are not shown are out of the view tree.
                let tabs = view.allSubviews.compactMap { $0 as? NSTabView }.flatMap { $0.tabViewItems.compactMap(\.view) }
                return ([view] + tabs).flatMap { [$0] + $0.allSubviews }.compactMap { $0 as? CommitSlider }
                    .first { $0.identifier?.rawValue == id }
            }
            for (name, value) in [("exposure", 40.0), ("temperature", -30.0), ("vignette", 50.0)] {
                if let s = slider(name, in: inspector) {
                    s.doubleValue = value
                    s.sendAction(s.action, to: s.target)
                }
                let good = await until {
                    guard let p = await self.currentProject(), let c = self.clip(p, first), let t = p.tracks.first,
                          let l = p.effectiveLook(c, on: t) else { return false }
                    return l[slider: name] == value
                }
                check("color slider \(name) sets the clip's look", good)
            }
            // A drag shows a live picture without changing the project, then applies once.
            if let s = slider("contrast", in: inspector) {
                let r1 = await rev()
                let lookID = await currentProject().flatMap { p in self.clip(p, first).flatMap { c in p.tracks.first.flatMap { p.effectiveLook(c, on: $0) } } }
                let task = Task { await s.simulateDrag([10, 20, 30, 40]) }
                // The dragged value reaches the player's look table (drawn at
                // once) or, for a change that needs a new composition, a still.
                let shown = await until(2) {
                    if self.previewShown { return true }
                    guard var l = lookID, let now = self.runtime.player.built?.live.current(l.id) else { return false }
                    l.contrast = 20
                    return now == LookUniforms(l) || { l.contrast = 10; return now == LookUniforms(l) }()
                }
                let unchanged = await rev() == r1
                await task.value
                let applied = await until {
                    guard let p = await self.currentProject(), let c = self.clip(p, first), let t = p.tracks.first else { return false }
                    return p.effectiveLook(c, on: t)?[slider: "contrast"] == 40
                }
                let cleared = await until(3) { !self.previewShown }
                let r2 = await rev()
                check("dragging a slider shows a live picture and changes nothing", shown && unchanged, "shown \(shown), unchanged \(unchanged)")
                check("letting go applies the value once and ends the preview", applied && cleared && r2 == r1 + 1,
                      "applied \(applied), cleared \(cleared), revisions +\(r2 - r1)")
            }
            _ = try await call("effect.add", ["clips": .array([.string(first.raw)]), "effect": .string("fade.in")])
            _ = await until { self.clip(self.project, first)?.effects.count == 1 }
            showTab("Effects")
            effectsPanel.update(project: project, selection: [first])
            if let fx = clip(await currentProject(), first)?.effects.first, let s = slider("\(fx.id.raw)|duration", in: effectsPanel) {
                s.doubleValue = 1.25
                s.sendAction(s.action, to: s.target)
            }
            ok = await until { (self.clip(await self.currentProject(), first)?.effects.first?.duration?.seconds ?? 0) == 1.25 }
            check("effect slider sets the effect's duration", ok, "\(clip(await currentProject(), first)?.effects.first?.duration?.seconds ?? -1)")
            if let s = slider("scale", in: effectsPanel) {
                s.doubleValue = 1.2
                s.sendAction(s.action, to: s.target)
            }
            ok = await until { (self.clip(await self.currentProject(), first)?.transform.scale ?? 0) == 1.2 }
            check("transform slider sets the clip's scale", ok, "\(clip(await currentProject(), first)?.transform.scale ?? -1)")

            // More of CapCut's keys: select all, clear, copy and paste, duplicate, marker, nudge, zoom.
            let all = await currentProject()?.tracks.flatMap(\.clips).count ?? 0
            await key("cmd+a", expect: { self.timeline.selection.count == all }, "select every clip")
            await key("escape", expect: { self.timeline.selection.isEmpty }, "clear the selection")
            if let firstMain = await currentProject()?.tracks.first?.clips.first?.id {
                timeline.select([firstMain])
                _ = handleKey("cmd+c")
                _ = await until { self.copiedClips == [firstMain] }
                check("cmd+c: copy the selection", copiedClips == [firstMain])
                let n = await currentProject()?.tracks.first?.clips.count ?? 0
                _ = try await call("player.seek", ["time": .number(0)])
                _ = await until { self.runtime.player.currentTime.seconds == 0 }
                await key("cmd+v", expect: { await self.currentProject()?.tracks.first?.clips.count == n + 1 }, "paste at the playhead")
                timeline.select([firstMain])
                await key("cmd+d", expect: { await self.currentProject()?.tracks.first?.clips.count == n + 2 }, "duplicate the selection")
            }
            let markers = await currentProject()?.markers.count ?? 0
            await key("m", expect: { await self.currentProject()?.markers.count == markers + 1 }, "marker at the playhead")
            if let o = await currentProject()?.tracks.last?.clips.first {
                timeline.select([o.id])
                await key(".", expect: { self.clip(await self.currentProject(), o.id)?.start == o.start + Time(seconds: frame) }, "nudge one frame later")
                await key(",", expect: { self.clip(await self.currentProject(), o.id)?.start == o.start }, "nudge one frame earlier")
            }
            let z = timeline.pixelsPerSecond
            await key("cmd+=", expect: { self.timeline.pixelsPerSecond > z * 1.2 }, "zoom in")
            await key("cmd+-", expect: { abs(self.timeline.pixelsPerSecond - z) < 1 }, "zoom out")
            await key("shift+z", expect: { self.timeline.pixelsPerSecond != z }, "zoom to fit")

            // ---- What the window gained for people: panels, menus, header buttons, drops.
            func setSlider(_ id: String, _ v: Double, in view: NSView) {
                if let s = slider(id, in: view) { s.doubleValue = v; s.sendAction(s.action, to: s.target) }
            }
            func current(_ id: EntityID) async -> Clip? { clip(await currentProject(), id) }

            // The Clip panel.
            showTab("Clip")
            let target = await currentProject()?.tracks.first?.clips.first?.id ?? c1
            timeline.select([target])
            _ = await until { self.lastPanelTarget == [target] }
            setSlider("speed", 1.5, in: clipPanel)
            ok = await until { abs((await current(target)?.speed ?? 0) - 1.5) < 0.001 }
            check("Clip panel: speed slider", ok, "\(await current(target)?.speed ?? -1)")
            if (try? await currentProject()?.asset(current(target)?.asset ?? "").info.audio) != nil {
                setSlider("gainDB", clipPanel.fader.position(of: -6), in: clipPanel)
                ok = await until { (await current(target)?.gainDB ?? 0) == -6 }
                check("Clip panel: volume slider", ok, "\(await current(target)?.gainDB ?? 0)")
                setSlider("fadeIn", 0.5, in: clipPanel)
                ok = await until { (await current(target)?.fadeIn.seconds ?? 0) == 0.5 }
                check("Clip panel: fade-in slider", ok)
                if let mute = clipPanel.controls["muted"] as? NSButton {
                    mute.state = .on
                    mute.sendAction(mute.action, to: mute.target)
                }
                ok = await until { await current(target)?.muted == true }
                check("Clip panel: mute checkbox", ok)
            }
            if let f = clipPanel.controls["cropLeft"] as? ScrubNumberField {
                f.value = 10
                f.onValueChange?(10, true)
            }
            ok = await until { (await current(target)?.transform.cropLeft ?? 0) == 0.1 }
            check("Clip panel: crop field", ok, "\(await current(target)?.transform.cropLeft ?? -1)")
            if let fit = clipPanel.controls["fit"] as? SegmentedChoice {
                fit.selectedIndex = 1
                fit.sendAction(fit.action, to: fit.target)
            }
            ok = await until { await current(target)?.transform.fit == .fill }
            check("Clip panel: fit segmented choice", ok)
            if let matte = clipPanel.controls["matte"] as? SegmentedChoice {
                matte.selectedIndex = 1
                matte.sendAction(matte.action, to: matte.target)
            }
            ok = await until { (try? await self.currentProject()?.asset(EntityID(asset)).matte) == .vision }
            check("Clip panel: person matte choice", ok)
            _ = try? await call("media.setMatte", ["id": .string(asset), "source": .string("none")])

            // Track header buttons.
            for (flag, track) in [(TimelineView.TrackFlag.locked, ov), (.hidden, ov), (.muted, main), (.solo, main)] {
                if let p = timeline.headerButtonPoint(track, flag) {
                    timeline.mouseDown(with: mouse(.leftMouseDown, p)); timeline.mouseUp(with: mouse(.leftMouseUp, p))
                }
                // As the window shows it: a click flips what is on screen.
                func value() async -> Bool? {
                    guard let t = timeline.project?.tracks.first(where: { $0.id == track }) else { return nil }
                    return TimelineView.isOn(flag, t)
                }
                ok = await until { await value() == true }
                if let p = timeline.headerButtonPoint(track, flag) {
                    timeline.mouseDown(with: mouse(.leftMouseDown, p)); timeline.mouseUp(with: mouse(.leftMouseUp, p))
                }
                let back = await until { await value() == false }
                check("track header: \(flag.rawValue) button turns on and off", ok && back)
            }

            // Markers: in the lane under the times, a click snaps to one, its menu removes it.
            if let mk = await currentProject()?.markers.first {
                let px = timeline.xPosition(mk.time) + 3
                drag(NSPoint(x: px, y: timeline.laneY), NSPoint(x: px, y: timeline.laneY))
                ok = await until { abs(self.runtime.player.currentTime.seconds - mk.time.seconds) < frame / 2 }
                check("a click on a marker goes to it", ok, "player \(runtime.player.currentTime.seconds), marker \(mk.time.seconds)")
                let n = await currentProject()?.markers.count ?? 0
                if let m = timeline.menu(for: mouse(.rightMouseDown, NSPoint(x: px, y: timeline.laneY))),
                   let i = m.items.first(where: { $0.title == "Remove Marker" }), let a = i.action {
                    NSApp.sendAction(a, to: i.target, from: i)
                }
                ok = await until { await self.currentProject()?.markers.count == n - 1 }
                check("marker menu: Remove Marker", ok)
            } else {
                check("a marker exists to test", false)
            }

            // Right-click menus on a clip and on a track header.
            if let c = await currentProject()?.tracks.first?.clips.first, let p = timeline.point(at: c.start + Time(seconds: 0.5), track: main) {
                let n = await currentProject()?.tracks.first?.clips.count ?? 0
                let m = timeline.menu(for: mouse(.rightMouseDown, p))
                check("clip menu lists split, copy, duplicate, delete", ["Split at Playhead", "Copy", "Duplicate", "Delete"].allSatisfy { t in m?.items.contains { $0.title == t } == true })
                if let i = m?.items.first(where: { $0.title == "Duplicate" }), let a = i.action { NSApp.sendAction(a, to: i.target, from: i) }
                ok = await until { await self.currentProject()?.tracks.first?.clips.count == n + 1 }
                check("clip menu: Duplicate", ok)
            }
            if let p = timeline.point(at: .zero, track: ov) {
                let hp = NSPoint(x: timeline.visibleRect.minX + 20, y: p.y)
                let n = await currentProject()?.tracks.count ?? 0
                if let m = timeline.menu(for: mouse(.rightMouseDown, hp)), let i = m.items.first(where: { $0.title == "Add Audio Track" }), let a = i.action {
                    NSApp.sendAction(a, to: i.target, from: i)
                }
                ok = await until { await self.currentProject()?.tracks.count == n + 1 }
                check("track menu: Add Audio Track", ok)
                let idx = await currentProject()?.tracks.firstIndex { $0.id == ov } ?? -1
                if let m = timeline.menu(for: mouse(.rightMouseDown, hp)), let i = m.items.first(where: { $0.title == "Move Down" }), let a = i.action {
                    NSApp.sendAction(a, to: i.target, from: i)
                }
                ok = await until { await self.currentProject()?.tracks.firstIndex { $0.id == ov } == idx - 1 }
                check("track menu: Move Down", ok, "index \(idx) -> \(await currentProject()?.tracks.firstIndex { $0.id == ov } ?? -1)")
                _ = try? await call("track.reorder", ["id": .string(ov.raw), "index": .number(Double(idx))])
                if let audio = await currentProject()?.tracks.last, audio.kind == .audio, audio.clips.isEmpty,
                   let ap = timeline.point(at: .zero, track: audio.id) {
                    if let m = timeline.menu(for: mouse(.rightMouseDown, NSPoint(x: timeline.visibleRect.minX + 20, y: ap.y))),
                       let i = m.items.first(where: { $0.title == "Remove Track…" }), let a = i.action {
                        NSApp.sendAction(a, to: i.target, from: i)
                    }
                    ok = await until { await self.currentProject()?.tracks.count == n }
                    check("track menu: Remove Track (empty, no question)", ok)
                }
            }

            // Importing a picture puts it on a free overlay track at the playhead.
            let png = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-uitest-\(UUID().uuidString).png")
            let img = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { r in NSColor.systemPink.setFill(); r.fill(); return true }
            if let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) { try? rep.representation(using: .png, properties: [:])?.write(to: png) }
            _ = try await call("player.seek", ["time": .number(1)])
            _ = await until { abs(self.runtime.player.currentTime.seconds - 1) < frame }
            if let session = openSession { await importAndAppend([png], in: session) }
            ok = await until {
                guard let p = await self.currentProject(), let a = p.media.first(where: { $0.path == png.path }) else { return false }
                return p.tracks.contains { t in t.kind == .overlay && t.clips.contains { $0.asset == a.id && abs($0.start.seconds - 1) < frame } }
            }
            check("import a picture: on an overlay track at the playhead", ok)
            await drop([URL(fileURLWithPath: path)], at: Time(seconds: 20), track: ov)
            ok = await until { await self.currentProject()?.tracks.first { $0.id == ov }?.clips.contains { abs($0.start.seconds - 20) < frame } == true }
            check("a file dropped on a track goes there at the drop time", ok)

            // The Media panel lists the pool; Add at playhead places the selected file.
            ok = await until { self.mediaPanel.rows.count == (self.project?.media.filter { !$0.isHyperFrames }.count ?? -1) }
            check("Media panel lists every file", ok, "\(mediaPanel.rows.count)")
            if let a = await currentProject()?.media.first(where: { $0.path == png.path }) {
                let n = await currentProject()?.tracks.flatMap(\.clips).filter { $0.asset == a.id }.count ?? 0
                mediaPanel.select([a.id])
                mediaPanel.addAtPlayhead()
                ok = await until { await self.currentProject()?.tracks.flatMap(\.clips).filter { $0.asset == a.id }.count == n + 1 }
                check("Media panel: Add at playhead", ok)
            }

            // The Words panel: an imported transcript, click a word, find a word.
            let json = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-uitest-\(UUID().uuidString).json")
            let ws = (0..<60).map { i in "{\"text\": \"w\(i)\", \"start\": \(Double(i)), \"end\": \(Double(i) + 0.6)}" }.joined(separator: ",")
            try? Data("{\"words\": [\(ws)]}".utf8).write(to: json)
            _ = try await call("transcript.import", ["asset": .string(asset), "path": .string(json.path)])
            ok = await until(5) { !self.wordsPanel.words.isEmpty }
            check("Words panel shows the transcript's words", ok, "\(wordsPanel.words.count) words")
            if wordsPanel.words.count > 2 {
                let w = wordsPanel.words[2]
                wordsPanel.text.setSelectedRange(NSRange(location: w.range.location + 1, length: 0))
                ok = await until { abs(self.runtime.player.currentTime.seconds - w.start) < frame }
                check("Words panel: a click on a word moves the playhead there", ok, "player \(runtime.player.currentTime.seconds), word \(w.start)")
                let wanted = (wordsPanel.text.string as NSString).substring(with: wordsPanel.words[1].range)
                wordsPanel.search.stringValue = wanted
                wordsPanel.find()
                ok = await until { self.wordsPanel.status.stringValue.contains("found") }
                check("Words panel: find a word", ok, wordsPanel.status.stringValue)
            }
            try? FileManager.default.trashItem(at: json, resultingItemURL: nil)

            // Marking a range on the ruler with ⌥ and deleting it.
            timeline.select([])
            let d0 = await currentProject()?.duration.seconds ?? 0
            let ra = timeline.xPosition(Time(seconds: 1)), rb = timeline.xPosition(Time(seconds: 2))
            drag(NSPoint(x: ra, y: timeline.rulerY), NSPoint(x: rb, y: timeline.rulerY), .option)
            check("⌥-drag on the ruler marks a range", timeline.markedRange != nil, "\(String(describing: timeline.markedRange))")
            await key("delete", expect: { abs((await self.currentProject()?.duration.seconds ?? 0) - (d0 - 1)) < 2 * frame }, "delete the marked range")

            // Menus run their tools and show real key equivalents from the live keymap.
            if let app = NSApp.delegate as? AppDelegate {
                let split = app.entries.first { ($0.representedObject as? AppDelegate.Entry)?.tool == "ui.split" }
                check("menu titles show the bound key", split?.title == "Split at Playhead" && split?.keyEquivalent == "b" && split?.keyEquivalentModifierMask == .command, split?.title ?? "")
                check("key glyphs", AppDelegate.glyphs("cmd+shift+z") == "⇧⌘Z" && AppDelegate.glyphs("shift+left") == "⇧←")
                let n = await currentProject()?.markers.count ?? 0
                if let m = app.entries.first(where: { ($0.representedObject as? AppDelegate.Entry)?.tool == "marker.add" }) { app.runEntry(m) }
                ok = await until { await self.currentProject()?.markers.count == n + 1 }
                check("Edit menu: Add Marker runs without its key", ok)

                app.showSettings(nil)
                ok = await until(4) { (app.settingsWindow?.leaves.count ?? 0) > 10 && app.settingsWindow?.bindings.count == self.runtime.keymap.current.bindings.count }
                check("Settings window lists settings and keys", ok, "\(app.settingsWindow?.leaves.count ?? 0) settings, \(app.settingsWindow?.bindings.count ?? 0) keys")
                if let settings = app.settingsWindow {
                    for query in ["cutRules.silence.minPause", "minimum pause"] {
                        settings.filter.stringValue = query
                        settings.applyFilter()
                        let value = settings.list.rows.count == 1 && settings.list.headings.count == 1 ? settings.list.rows[0].control.stringValue : nil
                        check("Settings finds \(query) under a heading and shows seconds", value?.hasSuffix(" s") == true, "\(settings.list.rows.count), \(value ?? "")")
                    }
                    settings.filter.stringValue = ""
                    settings.applyFilter()
                }
                app.settingsWindow?.close()

                app.showHistory(nil)
                let hw = historyList
                ok = await until(4) { hw.rows.count > 3 }
                check("History lists changes", ok && historyPopup.isShown, "\(hw.rows.count)")
                if hw.rows.count > 2 {
                    let r1 = await rev()
                    let back = hw.rows[2].revision
                    await hw.revert(to: back)
                    ok = await until { await rev() != r1 }
                    check("History: go back to an earlier revision", ok, "to \(back)")
                    _ = try? await call("history.redo", [:]); _ = try? await call("history.redo", [:])
                }
                historyPopup.close()
            }

            // Transport buttons under the picture.
            _ = try await call("player.seek", ["time": .number(1)])
            let seeked = await until(5) { abs(self.runtime.player.currentTime.seconds - 1) < frame }
            let stepFrom = runtime.player.currentTime.seconds
            if let b = window?.contentView?.allSubviews.compactMap({ $0 as? NSButton }).first(where: { $0.toolTip?.hasPrefix("Forward one frame") == true }) { b.performClick(nil) }
            ok = await until { abs(self.runtime.player.currentTime.seconds - (1 + frame)) < frame / 2 }
            check("transport: forward one frame button", ok, "seek landed \(seeked), before \(stepFrom), after \(runtime.player.currentTime.seconds)")
            if let b = window?.contentView?.allSubviews.compactMap({ $0 as? NSButton }).first(where: { $0.toolTip?.hasPrefix("Go to the start") == true }) { b.performClick(nil) }
            ok = await until { self.runtime.player.currentTime.seconds == 0 }
            check("transport: go to start button", ok)

            // Keyframe easing from the Effects panel.
            if let c = await currentProject()?.tracks.first?.clips.first {
                timeline.select([c.id])
                _ = try await call("player.seek", ["time": .number(c.start.seconds + 0.5)])
                _ = await until { abs(self.runtime.player.currentTime.seconds - (c.start.seconds + 0.5)) < frame }
                let src = c.sourceTime(at: c.start + Time(seconds: 0.5)).seconds
                _ = try await call("clip.setKeyframes", ["clip": .string(c.id.raw), "property": .string("scale"), "timeBase": .string("source"),
                                                         "keyframes": .array([.object(["time": .number(src), "value": .number(1.1)])])])
                _ = await until { await current(c.id)?.keyframes["scale"]?.isEmpty == false }
                showTab("Effects")
                effectsPanel.update(project: project, selection: [c.id])
                effectsPanel.playheadMoved(runtime.player.currentTime)
                if let seg = effectsPanel.allSubviews.compactMap({ $0 as? SegmentedChoice }).first(where: { $0.toolTip?.hasPrefix("How a value moves") == true }) {
                    seg.selectedIndex = 2
                    seg.onSelect?(2)
                }
                ok = await until { await current(c.id)?.keyframes["scale"]?.first?.easing == .hold }
                check("Effects panel: easing control sets the keyframe's easing", ok)
            }

            // Sliders fill from their neutral value.
            if let sp = slider("exposure", in: inspector) { check("a two-sided slider fills from 0", sp.neutral == 0) }
            if let sc = slider("scale", in: effectsPanel) { check("the scale slider fills from 1", sc.neutral == 1) }

            // Color presets: save, update, rename, apply, delete.
            if let c = await currentProject()?.tracks.first?.clips.first {
                timeline.select([c.id])
                _ = await until { self.lastPanelTarget == [c.id] }
                if let s = slider("exposure", in: inspector) { s.doubleValue = 25; s.sendAction(s.action, to: s.target) }
                _ = await until { (await self.currentProject()).flatMap { p in p.tracks.first.flatMap { t in self.clip(p, c.id).flatMap { p.effectiveLook($0, on: t) } } }?[slider: "exposure"] == 25 }
                let name = "self-test \(UUID().uuidString.prefix(6))"
                await inspector.savePreset(name, replace: false)
                ok = await until { self.inspector.gallery.names.contains(name) && self.inspector.selectedPreset == name }
                check("Color preset: save as new", ok, inspector.gallery.names.joined(separator: ","))
                check("Color preset: the last one used is remembered", UserDefaults.standard.string(forKey: InspectorView.lastPresetKey) == name)
                _ = try? await call("look.renameProfile", ["name": .string(name), "newName": .string(name + " b")])
                inspector.refreshPresets(select: name + " b")
                ok = await until { self.inspector.selectedPreset == name + " b" }
                check("Color preset: rename", ok)
                let looks = await currentProject()?.looks.count ?? 0
                inspector.loadProfile()
                ok = await until { (await self.currentProject()?.looks.count ?? 0) == looks + 1 }
                check("Color preset: apply to the clip", ok)
                await inspector.deletePreset(name + " b")
                ok = await until { !self.inspector.gallery.names.contains(name + " b") }
                check("Color preset: delete (to the Trash)", ok)
            }

            // Agent notes in the window.
            _ = try await call("notes.write", ["name": .string("spec"), "content": .string("# The edit\n\n- **cut** the pauses\n- keep it under 60 s"),
                                               "from": .number(1)])
            if let app = NSApp.delegate as? AppDelegate {
                app.showNotes(nil)
                ok = await until(4) { self.here == .plan && self.planPlace.tab == "Agent notes" && self.planPlace.notes.notes.count >= 1 }
                await planPlace.notes.open("spec")
                let shownText = planPlace.notes.text.string
                check("Agent Notes lists and shows a note as text", ok && shownText.contains("The edit") && shownText.contains("cut the pauses") && !shownText.contains("**"),
                      String(shownText.prefix(60)))
                go(to: .edit)

                app.showShortcuts(nil)
                let sc = app.shortcutsWindow?.rows ?? []
                check("Keyboard Shortcuts lists the keys", sc.contains { $0.key == "⇞" } && sc.contains { $0.key == "⌘B" } && sc.count > 30, "\(sc.count) rows")
                app.shortcutsWindow?.close()
            }

            // Page Up / Page Down / Return jump along clip edges.
            _ = try await call("player.seek", ["time": .number(5)])
            _ = await until { abs(self.runtime.player.currentTime.seconds - 5) < frame }
            // Jumps follow the main track's edges, the start and the end.
            let pj = await currentProject()
            let edges = ((pj?.tracks.first { $0.kind == .main }?.clips.flatMap { [$0.start.seconds, $0.end.seconds] } ?? []) + [0, pj?.duration.seconds ?? 0]).sorted()
            let prev = edges.last { $0 < 5 - frame / 2 } ?? 0, next = edges.first { $0 > 5 + frame / 2 } ?? 0
            await key("pagedown", expect: { abs(self.runtime.player.currentTime.seconds - next) < frame / 2 }, "end of the clip")
            _ = try await call("player.seek", ["time": .number(5)])
            _ = await until { abs(self.runtime.player.currentTime.seconds - 5) < frame }
            await key("return", expect: { abs(self.runtime.player.currentTime.seconds - prev) < frame / 2 }, "start of the clip")

            // Long timelines: hours in the time, zoom out to hours.
            check("time shows hours from an hour on", MainWindowController.format(Time(seconds: 10000)) == "2:46:40.00" && MainWindowController.format(Time(seconds: 61.5)) == "01:01.50")
            let zp = timeline.pixelsPerSecond
            timeline.pixelsPerSecond = 0.05
            check("the timeline zooms out to hours on one screen", timeline.pixelsPerSecond <= 0.06)
            timeline.pixelsPerSecond = zp

            // Export from the window (the menu's path after its save panel), in this release build.
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-uitest-\(UUID().uuidString).mp4")
            await startExport(path: out.path, preset: "lesson", overwrite: true, reveal: false)
            let exported = FileManager.default.fileExists(atPath: out.path)
            let verified = exported ? (try? await call("export.verify", ["path": .string(out.path)])) : nil
            check("export from the window writes a playable file", exported && (verified?["frames"]?.doubleValue ?? 0) > 0,
                  "\(message?.0 ?? "") frames \(verified?["frames"]?.doubleValue ?? 0)")
            // The Accent panel: pick a color and save.
            if let swatch = accentPanel.colorFields.first,
               let save = accentPanel.allSubviews.compactMap({ $0 as? NSButton }).first(where: { $0.title == "Use in film" }) {
                swatch.hex = "#12AB34"
                swatch.onChange?("#12AB34", true)
                save.performClick(nil)
            }
            ok = await until { await self.currentProject()?.accent?.acc == "#12AB34" }
            check("Accent panel saves the picked color", ok, await currentProject()?.accent?.css ?? "none")

            try await testLayers { check($0, $1, $2) }
            try await testPicture { check($0, $1, $2) }
            try await testColor { check($0, $1, $2) }
            try await testControls { check($0, $1, $2) }
            try await testTravel { check($0, $1, $2) }
            if let film = await currentProject()?.media.first(where: { $0.info.video != nil && !$0.isImage && $0.info.duration.seconds >= 34 }) {
                try await testShots(film.id) { check($0, $1, $2) }
            } else { check("a film for the shots", false, "") }
            try await testPlan { check($0, $1, $2) }
            try await testPlaces { check($0, $1, $2) }
            try await testPosts { check($0, $1, $2) }
            try await testFinishedFilm { check($0, $1, $2) }
            try await testFootage(out) { check($0, $1, $2) }
            // Only now: the picture is on the timeline that was exported and played.
            try? FileManager.default.trashItem(at: png, resultingItemURL: nil)
            await runtime.player.reopen()
            check("a lost file is named and the rest still plays", runtime.player.built?.duration == (await currentProject()?.duration) && runtime.player.lastError?.contains(png.lastPathComponent) == true,
                  runtime.player.lastError ?? "")
            refreshStatus()
            check("A missing file gives a name and a way to find it", toast.text.contains("Can’t find \(png.lastPathComponent).")
                  && toast.text.contains("Find Missing Files") && !toast.text.contains(png.path) && !toast.text.contains("media.relink"), toast.text)
            try await testInspectorEdges(asset: EntityID(asset)) { check($0, $1, $2) }
            try await testDrags(asset: EntityID(asset)) { check($0, $1, $2) }
            try await testAgentPresence { check($0, $1, $2) }
            try await testHands(asset: EntityID(asset)) { check($0, $1, $2) }
            try await testBlade(asset: EntityID(asset)) { check($0, $1, $2) }
            try await testPastes(asset: EntityID(asset)) { check($0, $1, $2) }
            try await testFine(asset: EntityID(asset)) { check($0, $1, $2) }
            try await testEdits(asset: EntityID(asset)) { check($0, $1, $2) }
            try await testGestures(asset: EntityID(asset)) { check($0, $1, $2) }
            try await testSteps(asset: EntityID(asset)) { check($0, $1, $2) }
            try await testLeaving(asset: EntityID(asset)) { check($0, $1, $2) }
            try await testHeld(asset: EntityID(asset)) { check($0, $1, $2) }
            try await testKeys(asset: EntityID(asset)) { check($0, $1, $2) }
            go(to: .edit, tab: "Clip")
            try await testMacCitizen { check($0, $1, $2) }

            // The skill's own picker page, when the setting names it: a color
            // set in the page and its save button (by id) set the accent, and
            // the page's CSS is the editor's for it (a redesign that changes
            // the math shows here).
            if accentTab.usesSkill {
                showTab("Accent")
                accentTab.refresh()
                accentTab.skill.reloadNow()
                let loaded = await until(30) { self.accentTab.skill.ready }
                check("Accent tab loads the skill's picker page", loaded, accentTab.skill.noteText)
                let js = "(typeof S !== 'undefined' && typeof render === 'function' && document.getElementById('save')) ? (S.mode = 'grad', S.stops[0] = '#C0FFEE', S.stops[1] = '#7A3CFF', S.angle = 45, render(), document.getElementById('save').click(), 'clicked') : 'the page has no S, render or #save: update this check'"
                let said = await accentTab.skill.run(js)
                ok = await until { await self.currentProject()?.accent?.acc == "#C0FFEE" }
                check("the skill's picker page saves the picked color", ok, "\(said) \(await currentProject()?.accent?.css ?? "none")")
                let same = accentTab.skill.lastCheck
                check("the page's CSS is the editor's for the same accent", same?.same == true,
                      same.map { "page: \($0.page) | editor: \($0.editor)" } ?? "nothing saved")
            }
        } catch {
            check("self-test ran to the end", false, "\(error)")
        }
        if await runtime.editor.session != nil { await testClosing { check($0, $1, $2) } }
        _ = try? await call("project.close", [:])
        await testNoProjectMenus { check($0, $1, $2) }
        step("checks done")
        try? FileManager.default.trashItem(at: dir, resultingItemURL: nil)
        step("tried to put the scratch film in the Trash")
        if let previous {
            _ = try? await call("project.open", ["path": .string(previous.path)])
            step("tried to open the earlier film")
        }
        go(to: wasAt.0, tab: wasAt.1.isEmpty ? nil : wasAt.1)
        step("back in place")
        let passed = results.filter { $0["ok"]?.boolValue == true }.count
        return .object(["passed": .number(Double(passed)), "failed": .number(Double(results.count - passed)), "checks": .array(results)])
    }
}

extension NSView {
    /// Every view under this one.
    var allSubviews: [NSView] { subviews + subviews.flatMap(\.allSubviews) }

    func firstSubview<T: NSView>(of type: T.Type) -> T? {
        allSubviews.lazy.compactMap { $0 as? T }.first
    }
}

/// Hands the window to tool closures; they only touch it on the main actor.
struct AppBox<T>: @unchecked Sendable { let value: T }
