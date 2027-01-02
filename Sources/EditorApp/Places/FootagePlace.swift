import AppKit
import EditorCore
import EditorKit

@MainActor
final class FootagePlace: Place {
    let name = PlaceName.footage
    let needsProject = false
    let view = NSView()
    let card: CardView
    let link: ShotFootage
    let heading: PageHeading? = PageHeading("Footage")
    private unowned let owner: MainWindowController
    private let more = SoftPopUp(frame: .zero, pullsDown: true)
    private let edit = SoftButton(title: "Go to Edit", target: nil, action: nil)

    init(_ owner: MainWindowController) {
        self.owner = owner
        card = CardView(owner)
        link = ShotFootage(owner)
        let stack = NSStackView(views: [heading!, link, card])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        view.cover(stack)
        for v in [heading!, link, card] as [NSView] {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        card.setContentHuggingPriority(.defaultLow, for: .vertical)
        stack.setCustomSpacing(stack.spacing + 12, after: link)
        card.onSelection = { [weak self] in self?.link.update() }
        card.onToCut = { [weak self] in self?.updateEdit() }
        more.addItem(withTitle: "Manage")
        for (name, action) in [("Make previews", #selector(AppDelegate.makePreviews(_:))), ("Copy used footage…", #selector(AppDelegate.copyFootage(_:))),
                               ("Find missing files…", #selector(AppDelegate.findFootage(_:)))] {
            more.menu?.addItem(withTitle: name, action: action, keyEquivalent: "").target = NSApp.delegate
        }
        more.menu?.addItem(.separator())
        more.menu?.addItem(withTitle: "Remove unused…", action: #selector(MediaPoolPanel.removeUnused), keyEquivalent: "").target = owner.mediaPanel
        edit.target = owner.mediaPanel
        edit.action = #selector(MediaPoolPanel.edit)
        edit.image = Theme.symbol("arrow.right", 12)
        edit.imagePosition = .imageTrailing
        edit.look = .main
        card.heading = heading
    }

    var actions: [NSView] { [more, edit] }

    /// One light button at a time: with files selected, adding them is what comes next.
    private func updateEdit() { edit.look = card.toCut.isHidden ? .main : .plain }

    func willShow() {
        owner.mediaPanel.lookAgain()
        card.reload()
        update()
    }

    func update() {
        let files = owner.mediaPanel.rows.filter { $0.layer == nil }
        let seconds = files.filter { !$0.isImage }.map(\.info.duration.seconds).reduce(0, +)
        var parts = ["\(files.count) file\(files.count == 1 ? "" : "s") in the project"]
        let layers = owner.mediaPanel.rows.count - files.count
        if layers > 0 {
            parts = files.isEmpty ? [] : ["\(files.count) file\(files.count == 1 ? "" : "s")"]
            parts.append("\(layers) layer\(layers == 1 ? "" : "s")")
        }
        if seconds > 0 { parts.append(MainWindowController.short(seconds)) }
        let away = owner.mediaPanel.places.values.filter { $0 == .preview }.count
        if away > 0 { parts.append("\(away) offline, using previews") }
        card.projectSummary = owner.project == nil ? "No project open" : owner.mediaPanel.rows.isEmpty ? "No footage in the project yet" : parts.joined(separator: " · ")
        more.isHidden = files.isEmpty
        card.projectChanged()
        link.update()
        edit.isHidden = owner.project == nil || owner.mediaPanel.rows.isEmpty || link.shot != nil
    }
}
