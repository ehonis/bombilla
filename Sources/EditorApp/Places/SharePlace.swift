import AppKit
import Posting
import SwiftUI

/// Where the finished film leaves: the export, the posts, and the accounts
/// they go to. What is confirmed, read and allowed is `PostModel`'s, whatever
/// is around it.
@MainActor
final class SharePlace: Place {
    let name = PlaceName.share
    let view = NSView()
    let form: ExportModel
    static let labels = ["Export", "Post", "Queue", "Sent", "Accounts"]
    let heading: PageHeading? = PageHeading("Share", tabs: SharePlace.labels)
    private let room = NSView(), slot = NSView(), nothing = NSView()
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
        nothing.wantsLayer = true
        func host(_ v: some View) -> NSView {
            let h = NSHostingView(rootView: v.tint(Color(Theme.you)))
            h.sizingOptions = []
            return h
        }
        current = owner.memory.tabs["share"].flatMap { Self.labels.contains($0) ? $0 : nil } ?? "Export"

        let side = Pane()
        side.fill(host(ExportForm(model: form)))
        columns = Columns(NSView(), slot, side)
        columns.showsLeft = false
        columns.onDrag = { [weak self] in
            self?.owner.memory.export = self?.columns.asked.right.map { Double($0) }
            self?.resized()
        }
        let say = NSTextField(labelWithString: "Open a project to export its film."), open = SoftButton(title: "Open…", target: app, action: #selector(AppDelegate.openProject(_:)))
        (say.font, say.textColor) = (Theme.body, Theme.quiet)
        let row = NSStackView(views: [say, open])
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        nothing.addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: nothing.leadingAnchor, constant: 24), row.topAnchor.constraint(equalTo: nothing.topAnchor, constant: 8)])
        for v in [heading!, room] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
            v.leadingAnchor.constraint(equalTo: view.leadingAnchor).isActive = true
            v.trailingAnchor.constraint(equalTo: view.trailingAnchor).isActive = true
        }
        NSLayoutConstraint.activate([heading!.topAnchor.constraint(equalTo: view.topAnchor), room.topAnchor.constraint(equalTo: heading!.bottomAnchor), room.bottomAnchor.constraint(equalTo: view.bottomAnchor)])
        posts = host(PostView(model: app.posting, showAccounts: { [weak self] in self?.tab = "Accounts" }, onPage: { [weak self] in self?.follow($0) }))
        accounts = host(AccountsView(model: app.accounts).frame(maxWidth: 796).padding(.leading, 8).frame(maxWidth: .infinity, alignment: .leading))
        heading!.onPick = { [weak self] in self?.tab = $0 }
        arrange()
    }

    var tabs: [String] { Self.labels }
    private var current: String
    var tab: String {
        get { current }
        set {
            // A question about a post is open: what it is about stays behind it.
            guard Self.labels.contains(newValue), newValue != current, owner.window?.attachedSheet == nil else { return heading!.select(current) }
            // Neither does a draft that cannot be saved go out of sight.
            guard mayLeave() || PostModel.Page(rawValue: newValue) == .post else { return heading!.select(current) }
            let last = current
            current = newValue
            turnPage()
            arrange()
            if last == "Export", current != last { leftExport() }
            if newValue == "Accounts", view.window != nil { app.accounts.check() }
            owner.pictureChanged()
        }
    }

    var showsPicture: Bool { current == "Export" && owner.project != nil }
    /// The film plays here while it is exported. Nothing here cuts it.
    func takes(_ keys: Keys) -> Bool { keys == .window || (keys == .play && showsPicture) }
    var needsProject: Bool { false }

    /// Whether posts are what the person sees: only then can they have read one.
    var showsPosts: Bool { view.window != nil && PostModel.Page(rawValue: current) != nil }
    #if DEBUG
    /// The self-test runs beside other work, where the app is not always the active one.
    var pretend: ((inout Sight) -> Void)?
    #endif

    /// What is written stays in sight, with why it could not be saved, until it is saved.
    func mayLeave() -> Bool { !showsPosts || app.posting.leave() }

    func willShow() {
        owner.mediaPanel.lookAgain()
        form.refresh()
        app.accounts.reload()
        turnPage()
        arrange()
        if current == "Accounts" { app.accounts.check() }
    }

    func didHide() {
        app.posting.flush()
        app.posting.left()
        leftExport()
    }

    /// A draft waits for a film that is being made, not for one that nobody makes.
    private func leftExport() { if form.progress == nil { app.posting.stopWaiting() } }

    func resized() { columns.asked.right = owner.sideWidth(owner.memory.export) }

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
        heading!.select(current)
        owner.memory.tabs["share"] = current
        let v = current == "Export" ? (owner.project == nil ? nothing : columns) : current == "Accounts" ? accounts : posts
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

    func update() {
        form.refresh()
        // A project was opened or closed while its export shows.
        if view.window != nil, current == "Export", (columns.superview != nil) != (owner.project != nil) {
            arrange()
            owner.pictureChanged()
        }
        count()
    }

    /// The line under the heading; also called every second, as posts go out by themselves.
    func count() {
        let posts = app.posting.poster.book.all(), queued = posts.filter(\.isQueued).count, drafts = posts.filter { $0.isDraft && !$0.isQueued }.count, sent = posts.filter { !$0.isDraft }.count
        func n(_ k: Int, _ one: String, _ many: String) -> String { "\(k) \(k == 1 ? one : many)" }
        switch current {
        case "Export":
            guard let p = owner.project else { heading!.numbers = "No project open"; return }
            heading!.numbers = ["\(p.settings.width) × \(p.settings.height)", "\(p.settings.frameRate.fps) fps", p.settings.dynamicRange == .sdr ? "" : "HDR", MainWindowController.short(p.duration.seconds)].filter { !$0.isEmpty }.joined(separator: " · ")
        case "Accounts":
            let k = app.accounts.list.count
            heading!.numbers = k == 0 ? "No account connected" : n(k, "account", "accounts")
        default:
            let parts = [drafts > 0 ? n(drafts, "draft", "drafts") : "", queued > 0 ? "\(queued) in the queue" : "", sent > 0 ? "\(sent) sent" : ""].filter { !$0.isEmpty }
            heading!.numbers = parts.isEmpty ? "Nothing posted yet" : parts.joined(separator: " · ")
        }
    }
}
