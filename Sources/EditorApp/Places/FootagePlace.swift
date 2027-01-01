import AppKit
import EditorCore
import EditorKit

@MainActor
final class FootagePlace: Place {
    let name = PlaceName.footage
    let view = NSView()
    let card: CardView
    let heading: PageHeading? = PageHeading("Footage")
    private unowned let owner: MainWindowController
    private let more = SoftPopUp(frame: .zero, pullsDown: true)
    private let edit = SoftButton(title: "Go to Edit", target: nil, action: nil)

    init(_ owner: MainWindowController) {
        self.owner = owner
        card = CardView(owner)
        for v in [heading!, card] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
            v.leadingAnchor.constraint(equalTo: view.leadingAnchor).isActive = true
            v.trailingAnchor.constraint(equalTo: view.trailingAnchor).isActive = true
        }
        NSLayoutConstraint.activate([heading!.topAnchor.constraint(equalTo: view.topAnchor), card.topAnchor.constraint(equalTo: heading!.bottomAnchor),
                                     card.bottomAnchor.constraint(equalTo: view.bottomAnchor)])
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
    var needsProject: Bool { false }

    func willShow() {
        owner.mediaPanel.lookAgain()
        card.reload()
        update()
    }

    func update() {
        let files = owner.mediaPanel.rows.filter { $0.layer == nil }
        let seconds = files.filter { !$0.isImage }.map(\.info.duration.seconds).reduce(0, +)
        var parts = ["\(files.count) file\(files.count == 1 ? "" : "s") in the project"]
        if seconds > 0 { parts.append(MainWindowController.short(seconds)) }
        let away = owner.mediaPanel.places.values.filter { $0 == .preview }.count
        if away > 0 { parts.append("\(away) offline, using previews") }
        card.projectSummary = owner.project == nil ? "No project open" : files.isEmpty ? "No footage in the project yet" : parts.joined(separator: " · ")
        more.isHidden = files.isEmpty
        edit.isHidden = owner.project == nil || owner.mediaPanel.rows.isEmpty
        card.projectChanged()
    }
}
