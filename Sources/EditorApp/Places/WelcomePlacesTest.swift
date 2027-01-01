import AppKit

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
        check("the empty Post page has no drafts column", (NSApp.delegate as? AppDelegate)?.posting.showsList == false, "")
        handleKey("cmd+2")
        let opened = await until { self.rail.selected == .footage && self.welcome.isHidden }
        check("Footage browses sources before a project is open", opened && footagePlace.view.window === window, here.rawValue)
        go(to: .edit)
        check("Welcome in Edit", await until { !self.welcome.isHidden && self.welcome.new.window === window }, "")
    }
}
