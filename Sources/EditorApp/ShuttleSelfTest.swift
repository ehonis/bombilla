import AppKit
import AVFoundation
import EditorCore
import MediaEngine

extension MainWindowController {
    func testShuttle(_ check: (String, Bool, String) -> Void) async throws {
        Stage.checkTransport(check)
        let p = runtime.player, old = timelineSettings, start = p.currentTime
        let zoom = timeline.pixelsPerSecond, loop = p.loop
        go(to: .edit)
        window?.makeFirstResponder(nil)
        await p.follow()
        p.setLoop(nil)
        try runtime.editor.settings.update { $0.timeline.followPlayhead = true }
        defer {
            fullPicture?.leave()
            shuttle.cancel()
            p.pause()
            p.setLoop(loop)
            try? runtime.editor.settings.update { $0.timeline = old }
            timeline.pixelsPerSecond = zoom
            timeline.scrollView?.contentView.scroll(to: .zero)
        }
        func key(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = [], up: Bool = false) {
            let number = fullPicture?.windowNumber ?? window?.windowNumber ?? 0
            if let e = NSEvent.keyEvent(with: up ? .keyUp : .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: number, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) {
                // Let the app's key monitor handle the event before reading
                // the rate. A queued key can still be behind a slow redraw.
                NSApp.sendEvent(e)
            }
        }
        func rate(_ value: Float) async -> Bool { await until(1) { p.player.rate == value } }
        _ = await until { self.timelineBar.follow.state == .on }
        check("Follow has a playhead symbol", timelineBar.follow.image != nil, "")
        timelineBar.follow.performClick(nil)
        check("the timeline button turns following off", await until { !self.timelineSettings.followPlayhead && self.timelineBar.follow.state == .off }, "")
        timelineBar.follow.performClick(nil)
        check("the timeline button turns following back on", await until { self.timelineSettings.followPlayhead && self.timelineBar.follow.state == .on }, "")
        await p.seek(Time(seconds: 4))
        for sign: Float in [1, -1] {
            for speed: Float in [1, 2, 4, 8] {
                if sign > 0 { key(37, "l") } else { key(38, "j") }
                check("shuttle at \(sign * speed)×", p.player.rate == sign * speed, "\(p.player.rate)")
            }
        }
        key(40, "k")
        check("K stops", await rate(0), "")
        await p.seek(Time(seconds: 3))
        key(37, "l")
        key(37, "l", up: true)
        let next = Time(seconds: 3) + (p.built?.frameRate ?? .fps30).frameDuration
        check("K and a tap step one frame", await until { p.currentTime == next && !p.isPlaying }, "\(p.currentTime)")
        for _ in 0..<10 {
            key(37, "l")
            key(37, "l", up: true)
            try await Task.sleep(for: .milliseconds(5))
        }
        let ten = next + Time(ticks: 10 * (p.built?.frameRate ?? .fps30).frameDuration.ticks)
        check("ten quick taps advance ten frames", await until { p.currentTime == ten }, "\(p.currentTime)")
        key(38, "j")
        check("K and held J go slowly", await rate(-0.5), "")
        let section = FoldingSection(key: "shuttle-test", title: "Test")
        let oldSection = runtime.editor.settings.current.openSections[section.storageKey]
        let open = section.isOpen
        window?.contentView?.addSubview(section)
        window?.makeFirstResponder(section.allSubviews.first { $0 is TakesKeys })
        key(49, " ")
        let folded = await until { section.isOpen != open }
        check("Space folds the focused section without cancelling the chord", folded && p.player.rate == -0.5, "")
        window?.makeFirstResponder(nil)
        section.removeFromSuperview()
        try runtime.editor.settings.update { $0.openSections[section.storageKey] = oldSection }
        key(38, "j", up: true)
        key(40, "k", up: true)
        check("letting go stops slow playback", await rate(0), "")

        key(40, "k")
        key(37, "l")
        check("held L goes slowly", await rate(0.5), "")
        p.play(rate: 0.5)
        key(37, "l", up: true)
        key(40, "k", up: true)
        try await Task.sleep(for: .milliseconds(100))
        check("letting go keeps another play request", p.player.rate == 0.5, "")
        p.pause()

        if let scroll = timeline.scrollView as? TimelineScroll {
            let clip = scroll.contentView
            timeline.pixelsPerSecond = 600
            clip.scroll(to: .zero)
            await p.seek(Time(seconds: 5))
            key(49, " ")
            check("Space starts at 1× and pages to the playhead", await until { p.player.rate == 1 && clip.bounds.minX > 0 }, "")
            timeline.zoom(by: 3, anchorX: timeline.header + 20)
            check("zoom keeps following", await until { clip.bounds.maxX > self.timeline.x(p.currentTime) }, "")
            for flags: CGEventFlags in [[], .maskCommand, .maskAlternate] {
                clip.scroll(to: .zero)
                let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                    wheel1: 30, wheel2: flags.isEmpty ? 1 : 90, wheel3: 0)
                event?.flags = flags
                if let event, let wheel = NSEvent(cgEvent: event) {
                    scroll.scrollWheel(with: wheel)
                    let held = scroll.byHand
                    scroll.follow(timeline, enabled: true)
                    check("vertical scrolling and zoom keep paging", !held && clip.bounds.minX > 0, "flags \(flags.rawValue)")
                } else { check("make a wheel event", false, "") }
            }
            if let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: 1, wheel3: 0),
               let wheel = NSEvent(cgEvent: event) {
                scroll.byHand = false
                scroll.scrollWheel(with: wheel)
                clip.scroll(to: .zero)
                scroll.follow(timeline, enabled: true)
                check("One sideways pixel holds a deferred scroll", scroll.byHand && clip.bounds.minX == 0, "")
                scroll.byHand = false
                scroll.follow(timeline, enabled: true)
            } else { check("make a slow wheel event", false, "") }
            func scrollAway() {
                let followed = clip.bounds.minX
                if let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: 2400, wheel3: 0),
                   let wheel = NSEvent(cgEvent: event) {
                    timeline.scrollView?.scrollWheel(with: wheel)
                    // An event made here has no window. Apply its horizontal
                    // displacement if AppKit did not move the clip view.
                    if clip.bounds.minX == followed { clip.scroll(to: .zero) }
                }
            }
            let followed = clip.bounds.minX
            scrollAway()
            let scrolled = clip.bounds.minX
            try await Task.sleep(for: .milliseconds(200))
            check("a scroll by hand holds the page", p.isPlaying && clip.bounds.maxX < timeline.x(p.currentTime), "\(followed) → \(scrolled) → \(clip.bounds.minX)")
            // No window tick sees the stopped player.
            p.pause()
            p.play()
            check("a restart between ticks follows again", await until { p.isPlaying && clip.bounds.maxX > self.timeline.x(p.currentTime) }, "")
            scrollAway()
            key(49, " ")
            check("Space stops", await rate(0), "")
            key(49, " ")
            check("starting again follows again", await until { clip.bounds.maxX > self.timeline.x(p.currentTime) }, "")
            p.pause()
        }
        go(to: .share, tab: "Export")
        window?.makeFirstResponder(nil)
        await p.seek(Time(seconds: 4))
        key(38, "j")
        let reverse = await rate(-1)
        key(40, "k")
        let stopped = await rate(0)
        key(40, "k", up: true)
        key(37, "l")
        let forward = await rate(1)
        p.pause()
        check("J K L shuttle in Share Export", here == .share && reverse && stopped && forward, "")
        go(to: .edit)
        await p.seek(Time(seconds: 4))
        let selection = timeline.selection.sorted()
        if let id = project?.tracks.first?.clips.first?.id { timeline.select([id]) }
        key(3, "f", [.shift, .command])
        check("full picture by key", await until { self.fullPicture?.isVisible == true }, "")
        await testCoveredMenu("the full-screen picture", check)
        if let picture = fullPicture {
            picture.reveal()
            picture.resignKey()
            picture.makeKey()
            check("controls hide again after returning to full picture", await until(6) { picture.controlsHidden }, "")
        }
        let before = revision
        key(17, "t", .command)
        key(26, "7", [.command, .option])
        try await Task.sleep(for: .milliseconds(200))
        check("full picture shields edit and place shortcuts", revision == before && fullPicture != nil && here == .edit, "")
        let picked = timeline.selection
        key(2, "d", .command)
        key(6, "z", .command)
        key(7, "x", .command)
        key(9, "v", .command)
        key(11, "b", .command)
        try await Task.sleep(for: .milliseconds(200))
        let unchanged = await revisionNow() == before
        check("full picture blocks editing menu equivalents", fullPicture != nil && !picked.isEmpty && picked == timeline.selection && unchanged, "")
        timeline.select(selection)
        key(38, "j")
        check("J in full picture", await rate(-1), "")
        key(49, " ")
        check("Space in full picture", await rate(0), "")
        let paused = p.currentTime
        key(53, "\u{1b}")
        check("Escape keeps the place and time", await until { self.fullPicture == nil && self.here == .edit && p.currentTime == paused }, "")
        await p.seek(start)
    }
}
