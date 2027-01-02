import AppKit
import Posting

extension MainWindowController {
    func testWelcomePlaces(_ check: (String, Bool, String) -> Void) async {
        guard let window else { return }
        _ = await front(window)
        func click(_ name: PlaceName) {
            guard let item = rail.allSubviews.compactMap({ $0 as? RailItem }).first(where: { $0.place == name }) else { return }
            let at = item.convert(NSPoint(x: item.bounds.midX, y: item.bounds.midY), to: nil)
            item.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: at, modifierFlags: [],
                                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                  context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        check("Welcome has no selected place", rail.selected == nil && !welcome.isHidden, "")
        click(.color)
        check("Color waits for a film on the rail and keyboard", !handleKey("cmd+4") && rail.selected == nil, "")
        let color = try? await call("ui.place", ["place": .string("color")])
        check("ui.place also refuses Color on Welcome", color == nil && rail.selected == nil, here.rawValue)
        for (name, key, button) in [(PlaceName.plan, "cmd+1", welcome.plan), (.edit, "cmd+3", welcome.new)] {
            let target = button.target, action = button.action
            var count = 0
            let counter = PopupTarget { count += 1 }
            button.target = counter
            button.action = #selector(PopupTarget.changed)
            click(name)
            handleKey(key)
            check("Welcome starts \(name.title) with its own button by rail and key", count == 2 && rail.selected == nil, "\(count)")
            button.target = target
            button.action = action
            withExtendedLifetime(counter) {}
        }
        click(.share)
        check("Share without a project has posts and accounts, with no Export", welcome.isHidden && rail.selected == .share && sharePlace.tabs == ["Post", "Queue", "Sent", "Accounts"] && sharePlace.tab != "Export", sharePlace.tab)
        // A new app is there already. After another part Share is on the tab that part looked at last.
        sharePlace.tab = "Post"
        let posts = (NSApp.delegate as? AppDelegate)?.posting
        check("the empty Post page has no drafts column", posts?.showsList == false,
              "\(sharePlace.tab), \(posts?.page.rawValue ?? "none"), open \(posts?.draft?.title ?? "none"), \(posts?.posts.filter(\.isDraft).map(\.title) ?? [])")
        handleKey("cmd+2")
        let opened = await until { self.rail.selected == .footage && self.welcome.isHidden }
        check("Footage browses sources before a project is open", opened && footagePlace.view.window === window, here.rawValue)
        go(to: .edit)
        check("Welcome in Edit", await until { !self.welcome.isHidden && self.welcome.new.window === window }, "")
    }

    func testShareTab(_ url: URL, _ check: (String, Bool, String) -> Void) async throws {
        go(to: .share, tab: "Export")
        go(to: .color)
        try await runtime.editor.closeProject()
        _ = await until { self.project == nil && !self.welcome.isHidden }
        let sized = try? await call("ui.place", ["width": .number(Double(window?.frame.width ?? 1200))])
        check("a size-only ui.place still works after closing in Color", sized != nil && !welcome.isHidden, here.rawValue)
        go(to: .share)
        if let tabs = sharePlace.heading?.tabs, let i = sharePlace.tabs.firstIndex(of: "Sent") {
            let r = tabs.places[i]
            tabs.mouseDown(with: mouse(.leftMouseDown, NSPoint(x: r.midX, y: r.midY), in: tabs))
        }
        check("visiting Sent from Welcome leaves Export as the film’s tab", sharePlace.tab == "Sent" && memory.tabs["share"] == "Export", sharePlace.tab)
        _ = try await runtime.editor.openProject(at: url.path)
        let restored = await until { self.project != nil && self.here == .share && self.sharePlace.tab == "Export" }
        check("opening a film with Share in front restores Export", restored && sharePlace.showsPicture, sharePlace.tab)
        try await runtime.editor.closeProject()
        _ = await until { self.project == nil && !self.welcome.isHidden }
        go(to: .share, tab: "Queue")
        go(to: .footage)
        _ = try await runtime.editor.openProject(at: url.path)
        _ = await until { self.project != nil }
        go(to: .share)
        check("Share also restores Export when opened later", sharePlace.tab == "Export", sharePlace.tab)
        #if DEBUG
        if ProcessInfo.processInfo.environment["BOMBILLA_FAKE_PLATFORMS"] == "connected",
           let model = (NSApp.delegate as? AppDelegate)?.posting {
            try await runtime.editor.closeProject()
            _ = await until { self.project == nil && !self.welcome.isHidden }
            go(to: .share, tab: "Post")
            model.new()
            model.draft?.title = "Still writing"
            let typed = await typeInPostTitle(model)
            _ = try await runtime.editor.openProject(at: url.path)
            _ = await until { self.project != nil }
            check("opening a film leaves the keyboard in the draft being written",
                  typed && sharePlace.tab == "Post" && (window as? EditorWindow)?.typing == true, sharePlace.tab)
            window?.makeFirstResponder(nil)
            model.discard()
            go(to: .share, tab: "Export")
            try await runtime.editor.closeProject()
            _ = await until { self.project == nil && !self.welcome.isHidden }
            var queued = Post(title: "From the queue")
            queued.queue = model.poster.book.end
            try model.poster.book.save(draft: queued)
            go(to: .share, tab: "Queue")
            model.open(queued.id)
            _ = await until { self.sharePlace.tab == "Post" }
            _ = try await runtime.editor.openProject(at: url.path)
            _ = await until { self.project != nil }
            check("an open draft from Queue stays ahead of the saved tab", sharePlace.tab == "Post" && model.inView == queued.id, sharePlace.tab)
            if model.draft?.id == queued.id { model.discard() }
            go(to: .share, tab: "Export")
        }
        #endif
        go(to: .edit)
    }
}
