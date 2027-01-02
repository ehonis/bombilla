import AppKit
import EditorCore

extension MediaPoolPanel {
    /// Other apps see a file URL. Within this project the id also identifies
    /// the take, even when two assets refer to the same file.
    static let fileType = NSPasteboard.PasteboardType("bombilla.footage")

    static func writer(_ a: MediaAsset, original: String? = nil) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        if a.layer == nil, let original { item.setString(URL(fileURLWithPath: original).absoluteString, forType: .fileURL) }
        item.setString(a.id.raw, forType: a.layer == nil ? fileType : layerType)
        return item
    }

    enum Drop {
        case library([MediaAsset])
        case files([URL], [EntityID])

        var count: Int {
            switch self {
            case .library(let assets): assets.count
            case .files(let urls, let layers): urls.count + layers.count
            }
        }
    }

    static func drop(_ board: NSPasteboard, in p: Project) -> Drop? {
        if let assets = libraryFiles(board, in: p) { return .library(assets) }
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let layers = (board.pasteboardItems ?? []).compactMap { $0.string(forType: layerType) }.map { EntityID($0) }
        return urls.isEmpty && layers.isEmpty ? nil : .files(urls, layers)
    }

    static func libraryFiles(_ board: NSPasteboard, in p: Project) -> [MediaAsset]? {
        guard let items = board.pasteboardItems, !items.isEmpty else { return nil }
        let assets = items.compactMap { item -> MediaAsset? in
            guard let raw = item.string(forType: fileType) ?? item.string(forType: layerType) else { return nil }
            return try? p.asset(EntityID(raw))
        }
        return assets.count == items.count ? assets : nil
    }
}

extension MediaAsset {
    /// The same file in the same place. Marks and a name may differ.
    func isFile(of other: MediaAsset) -> Bool { path == other.path && fingerprint == other.fingerprint && layer == other.layer }

    func attach(to card: EntityID) -> AttachToCard {
        AttachToCard(card: card, media: id, from: marks?.start, to: marks?.end)
    }
}
