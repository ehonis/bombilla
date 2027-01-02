import AppKit
import Posting
import SwiftUI

/// Where the finished film leaves: the export, the posts, and the accounts
/// they go to. What is confirmed, read and allowed is `PostModel`'s, whatever
/// is around it.
@MainActor
final class SharePlace: Place {
    let name = PlaceName.share
    let needsProject = false
    let view = NSView()
    let form: ExportModel
    static let labels = ["Export", "Post", "Queue", "Sent", "Accounts"]
    let heading: PageHeading? = PageHeading("Share", tabs: SharePlace.labels)
    private let room = NSView(), slot = NSView()
    /// The film as large as there is room for, and the form in a pane beside it, as in Color.
    private let columns: Columns
    private(set) var posts = NSView()
    private var accounts = NSView()
    private unowned let owner: MainWindowController
    private let app: AppDelegate

    init(_ owner: MainWindowController) {
        self.owner = owner
        app = NSApp.delegate as! AppDelegate
        form = ExportModel(owner)
        func host(_ v: some View) -> NSView {
            let h = NSHostingView(rootView: v.tint(Color(Theme.text)))
            h.sizingOptions = []
            return h
        }
        current = Self.savedTab(owner)

        let side = Pane()
        side.fill(host(ExportForm(model: form)))
        columns = Columns(NSView(), slot, side)
        columns.showsLeft = false
        columns.onDrag = { [weak self] in
            self?.owner.memory.export = self?.columns.asked.right.map { Double($0) }
            self?.resized()
        }
        for v in [heading!, room] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
            v.leadingAnchor.constraint(equalTo: view.leadingAnchor).isActive = true
            v.trailingAnchor.constraint(equalTo: view.trailingAnchor).isActive = true
        }
        NSLayoutConstraint.activate([heading!.topAnchor.constraint(equalTo: view.topAnchor), room.topAnchor.constraint(equalTo: heading!.bottomAnchor), room.bottomAnchor.constraint(equalTo: view.bottomAnchor)])
        posts = host(PostView(model: app.posting, showAccounts: { [weak self] in self?.tab = "Accounts" }, export: form, onPage: { [weak self] in self?.follow($0) }))
        accounts = host(AccountsView(model: app.accounts, posting: app.posting, showPost: { [weak self] in self?.tab = "Post" }).frame(maxWidth: 796).padding(.leading, 8).frame(maxWidth: .infinity, alignment: .leading))
        heading!.onPick = { [weak self] in self?.tab = $0 }
        arrange()
    }

    var tabs: [String] { owner.project == nil ? Array(Self.labels.dropFirst()) : Self.labels }
    private static func savedTab(_ owner: MainWindowController) -> String {
        owner.memory.tabs["share"].flatMap { labels.contains($0) ? $0 : nil } ?? "Export"
    }

    private var current: String
    private var restoreAfterWelcome = false
    /// The place comes up, and the part it had last is not where the person comes from.
    private var arrives = false
    var tab: String {
        get { current }
        set {
            // A question about a post is open: what it is about stays behind it.
            guard tabs.contains(newValue), newValue != current, owner.window?.attachedSheet == nil else { return heading!.select(current) }
            // Neither does a draft that cannot be saved go out of sight.
            guard mayLeave() || PostModel.Page(rawValue: newValue) == .post else { return heading!.select(current) }
            let last = current, draft = showsPosts && !arrives && newValue == "Accounts" ? app.posting.draft?.id : nil
            current = newValue
            turnPage()
            arrange()
            if last == "Export", current != last { app.posting.stopWaiting() }
            if current != last, last == "Accounts" || current == "Accounts" { app.accounts.visit(from: draft) }
            if last == "Accounts" || current == "Accounts" || current == "Export" { FilmPlayer.pauseAll() }
            if newValue == "Accounts", view.window != nil { app.accounts.check() }
            owner.pictureChanged()
        }
    }

    var showsPicture: Bool { current == "Export" && owner.project != nil }
    /// The film plays here while it is exported. Nothing here cuts it.
    func takes(_ keys: Keys) -> Bool { keys == .window || (keys == .play && showsPicture) }

    /// Whether posts are what the person sees: only then can they have read one.
    var showsPosts: Bool { view.window != nil && PostModel.Page(rawValue: current) != nil }
    #if DEBUG
    /// The self-test runs beside other work, where the app is not always the active one.
    var pretend: ((inout Sight) -> Void)?
    #endif

    /// What is written stays in sight, with why it could not be saved, until it is saved.
    func mayLeave() -> Bool { !showsPosts || app.posting.leave() }

    func willShow() {
        arrives = true
        owner.mediaPanel.lookAgain()
        form.refresh()
        app.accounts.reload()
        if owner.project == nil { restoreAfterWelcome = true }
        if !tabs.contains(current) { current = "Post" }
        turnPage()
        arrange()
        if current == "Accounts" { app.accounts.check() }
    }

    func didHide() {
        app.posting.flush()
        app.posting.left()
        app.posting.stopWaiting()
        if current == "Accounts" { app.accounts.visit(from: nil) }
    }

    func resized() { arrives = false; columns.asked.right = owner.sideWidth(owner.memory.export) }

    /// A post was opened from elsewhere. It wins over the part that was in front when the place
    /// was last left, which would turn the page and open another one.
    func show(_ p: PostModel.Page) { if owner.here == .share { follow(p) } else { current = p.rawValue } }

    /// The list of posts goes to the part that was chosen.
    private func turnPage() {
        guard let p = PostModel.Page(rawValue: current) else { return app.posting.left() }
        if p != app.posting.page { app.posting.turn(to: p) }
        // A draft that cannot be saved stays open.
        current = app.posting.page.rawValue
    }

    /// The page changed by itself: a draft was opened from the queue, or a post went out.
    private func follow(_ p: PostModel.Page) {
        guard PostModel.Page(rawValue: current) != nil, p.rawValue != current else { return }
        current = p.rawValue
        arrange()
    }

    private func arrange() {
        showTabs()
        if owner.project != nil { owner.memory.tabs["share"] = current }
        let v = current == "Export" ? columns : current == "Accounts" ? accounts : posts
        if v.superview !== room {
            room.subviews.forEach { $0.removeFromSuperview() }
            room.cover(v)
        }
        if v === columns {
            // The film is looked at here, not worked on.
            owner.stage.isBare = true
            slot.cover(owner.stage)
        }
        count()
    }

    private func showTabs() {
        if let control = heading?.tabs, control.segmentCount != tabs.count {
            control.segmentCount = tabs.count
            for (i, label) in tabs.enumerated() { control.setLabel(label, forSegment: i) }
            control.invalidateIntrinsicContentSize()
        }
        heading?.select(current)
    }

    func update() {
        form.refresh()
        if restoreAfterWelcome, owner.project != nil {
            restoreAfterWelcome = false
            let saved = Self.savedTab(owner)
            if view.window == nil { current = saved }
            else {
                let writing = app.posting.draft != nil && (owner.window as? EditorWindow)?.typing == true
                if current != "Post" || (!writing && app.posting.draft?.isQueued != true) { tab = saved }
            }
        }
        if view.window != nil { showTabs() }
        count()
    }

    /// The line under the heading; also called every second, as posts go out by themselves.
    func count() {
        func n(_ k: Int, _ one: String, _ many: String) -> String { "\(k) \(k == 1 ? one : many)" }
        switch current {
        case "Export":
            guard let p = owner.project else { heading!.numbers = "No project open"; return }
            heading!.numbers = ["\(p.settings.width) × \(p.settings.height)", "\(p.settings.frameRate.fps) fps", p.settings.dynamicRange == .sdr ? "" : "HDR", MainWindowController.short(p.duration.seconds)].filter { !$0.isEmpty }.joined(separator: " · ")
        case "Accounts":
            let k = app.accounts.list.count
            heading!.numbers = k == 0 ? "No account connected" : n(k, "account", "accounts")
        default:
            heading!.numbers = Self.summary(app.posting.poster.book.all())
        }
    }
}
