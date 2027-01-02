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

        /// What shots made from it can be promised while the mouse still holds it.
        enum Promise: Equatable {
            case nothing, shots(Int)
            /// The name of one doesn't tell whether it is footage.
            case some

            @MainActor var words: String {
                switch self {
                case .nothing: ""
                case .shots(let n): "Add \(PlanToCut.shots(n))"
                case .some: "Make shots from these files"
                }
            }
        }

        @MainActor func promise(in p: Project) -> Promise {
            switch self {
            case .library(let assets): return assets.isEmpty ? .nothing : .shots(assets.count)
            case .files(let urls, let layers):
                let all = urls.map { Incoming.looks($0, in: p) } + layers.map { id in (try? p.asset(id)) == nil ? .wrong : .right }
                if all.contains(.unknown) { return .some }
                let n = all.filter { $0 == .right }.count
                return n == 0 ? .nothing : .shots(n)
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
    func attach(to card: EntityID) -> AttachToCard {
        AttachToCard(card: card, media: id, from: marks?.start, to: marks?.end)
    }
}
