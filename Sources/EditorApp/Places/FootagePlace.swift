import AppKit
import EditorCore
import EditorKit

/// Where footage comes in: what the project has, and what is on a card.
@MainActor
final class FootagePlace: Place {
    let name = PlaceName.footage
    let view = NSView()
    let card: CardView
    let heading: PageHeading? = PageHeading("Footage")
    private unowned let owner: MainWindowController
    private let find = SoftButton(title: "Find missing files…", target: nil, action: nil), previews = SoftButton(title: "Make previews", target: nil, action: nil)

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
        (find.target, find.action) = (NSApp.delegate, #selector(AppDelegate.findFootage(_:)))
        (previews.target, previews.action) = (NSApp.delegate, #selector(AppDelegate.makePreviews(_:)))
        find.toolTip = "Look in a folder for files that moved"
        previews.toolTip = "Small copies to edit with while the originals are away"
    }

    var actions: [NSView] { [find, previews] }
    var needsProject: Bool { false }

    func willShow() {
        owner.mediaPanel.lookAgain()
        card.reload()
    }

    func update() {
        let files = owner.mediaPanel.rows.filter { $0.layer == nil }, places = owner.mediaPanel.places
        let missing = files.filter { places[$0.id] == .missing }.count, away = files.filter { places[$0.id] == .preview }.count
        let seconds = files.filter { !$0.isImage }.map(\.info.duration.seconds).reduce(0, +)
        var parts = ["\(files.count) file\(files.count == 1 ? "" : "s") in the project"]
        if seconds > 0 { parts.append(MainWindowController.short(seconds)) }
        if away > 0 { parts.append("\(away) edited from previews") }
        if missing > 0 { parts.append("\(missing) missing") }
        heading!.numbers = owner.project == nil ? "No project open" : files.isEmpty ? "No footage in the project yet" : parts.joined(separator: " · ")
        find.isHidden = missing == 0
        previews.isEnabled = !files.isEmpty
        card.projectChanged()
    }
}
