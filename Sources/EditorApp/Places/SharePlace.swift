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
    private let heading = PageHeading("Share", tabs: SharePlace.labels)
    private let room = NSView(), slot = NSView(), export = NSView()
    private var posts = NSView(), accounts = NSView()
    private var tall: NSLayoutConstraint!, wide: NSLayoutConstraint!
    private unowned let owner: MainWindowController
    private let app: AppDelegate

    init(_ owner: MainWindowController) {
        self.owner = owner
        app = NSApp.delegate as! AppDelegate
        form = ExportModel(owner)
        func host(_ v: some View) -> NSView {
            let h = NSHostingView(rootView: v.tint(Color(Theme.you)))
            h.sizingOptions = []
            return h
        }
        current = owner.memory.tabs["share"].flatMap { Self.labels.contains($0) ? $0 : nil } ?? "Export"

        let side = host(ExportForm(model: form))
        for v in [slot, side] {
            v.translatesAutoresizingMaskIntoConstraints = false
            export.addSubview(v)
            v.topAnchor.constraint(equalTo: export.topAnchor).isActive = true
            v.bottomAnchor.constraint(equalTo: export.bottomAnchor).isActive = true
        }
        tall = slot.widthAnchor.constraint(equalTo: export.widthAnchor, multiplier: 0.38)
        wide = slot.widthAnchor.constraint(equalTo: export.widthAnchor, multiplier: 0.52)
        // Under what holds the window at its size (500): they give, it does not.
        for c in [tall!, wide!] { c.priority = .init(490) }
        NSLayoutConstraint.activate([
            slot.leadingAnchor.constraint(equalTo: export.leadingAnchor), side.leadingAnchor.constraint(equalTo: slot.trailingAnchor),
            side.trailingAnchor.constraint(equalTo: export.trailingAnchor), slot.widthAnchor.constraint(greaterThanOrEqualToConstant: 440), wide,
        ])
        for v in [heading, room] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
            v.leadingAnchor.constraint(equalTo: view.leadingAnchor).isActive = true
            v.trailingAnchor.constraint(equalTo: view.trailingAnchor).isActive = true
        }
        NSLayoutConstraint.activate([heading.topAnchor.constraint(equalTo: view.topAnchor), room.topAnchor.constraint(equalTo: heading.bottomAnchor), room.bottomAnchor.constraint(equalTo: view.bottomAnchor)])
        posts = host(PostView(model: app.posting, showAccounts: { [weak self] in self?.tab = "Accounts" }, onPage: { [weak self] in self?.follow($0) }))
        accounts = host(AccountsView(model: app.accounts).frame(maxWidth: 780).padding(.leading, 8).frame(maxWidth: .infinity, alignment: .leading))
        heading.onPick = { [weak self] in self?.tab = $0 }
        arrange()
    }

    var tabs: [String] { Self.labels }
    private var current: String
    var tab: String {
        get { current }
        set {
            // A question about a post is open: what it is about stays behind it.
            guard Self.labels.contains(newValue), newValue != current, owner.window?.attachedSheet == nil else { return heading.select(current) }
            current = newValue
            turnPage()
            arrange()
            if newValue == "Accounts", view.window != nil { app.accounts.check() }
            owner.pictureChanged()
        }
    }

    var showsPicture: Bool { current == "Export" }
    var needsProject: Bool { false }

    /// Whether posts are what the person sees: only then can they have read one.
    var showsPosts: Bool { view.window != nil && PostModel.Page(rawValue: current) != nil }

    func willShow() {
        form.refresh()
        app.accounts.reload()
        turnPage()
        arrange()
        if current == "Accounts" { app.accounts.check() }
    }

    func didHide() {
        app.posting.flush()
        app.posting.left()
        owner.stage.player.overlay.isHidden = false
    }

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
        heading.select(current)
        owner.memory.tabs["share"] = current
        let v = current == "Export" ? export : current == "Accounts" ? accounts : posts
        if v.superview !== room {
            room.subviews.forEach { $0.removeFromSuperview() }
            room.cover(v)
        }
        if v === export { slot.cover(owner.stage) }
        // The film is looked at here, not worked on.
        owner.stage.player.overlay.isHidden = v === export
        count()
    }

    func update() {
        if let s = owner.project?.settings {
            let isTall = s.height > s.width
            tall.isActive = isTall
            wide.isActive = !isTall
        }
        form.refresh()
        count()
    }

    /// The line under the heading; also called every second, as posts go out by themselves.
    func count() {
        let posts = app.posting.poster.book.all(), queued = posts.filter(\.isQueued).count, drafts = posts.filter { $0.isDraft && !$0.isQueued }.count, sent = posts.filter { !$0.isDraft }.count
        func n(_ k: Int, _ one: String, _ many: String) -> String { "\(k) \(k == 1 ? one : many)" }
        switch current {
        case "Export":
            guard let p = owner.project else { heading.numbers = "No project open"; return }
            heading.numbers = ["\(p.settings.width) × \(p.settings.height)", "\(p.settings.frameRate.fps) fps", p.settings.dynamicRange == .sdr ? "" : "HDR", MainWindowController.short(p.duration.seconds)].filter { !$0.isEmpty }.joined(separator: " · ")
        case "Accounts":
            let k = app.accounts.list.count
            heading.numbers = k == 0 ? "No account connected" : n(k, "account", "accounts")
        default:
            let parts = [drafts > 0 ? n(drafts, "draft", "drafts") : "", queued > 0 ? "\(queued) in the queue" : "", sent > 0 ? "\(sent) sent" : ""].filter { !$0.isEmpty }
            heading.numbers = parts.isEmpty ? "Nothing posted yet" : parts.joined(separator: " · ")
        }
    }
}
