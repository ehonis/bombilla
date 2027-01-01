import AppKit
import EditorCore

extension MediaPoolPanel {
    /// Other apps see a file URL. Within this project the id also identifies
    /// the take, even when two assets refer to the same file.
    static let fileType = NSPasteboard.PasteboardType("bombilla.footage")

    static func writer(_ a: MediaAsset) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        if a.layer == nil { item.setString(URL(fileURLWithPath: a.path).absoluteString, forType: .fileURL) }
        item.setString(a.id.raw, forType: a.layer == nil ? fileType : layerType)
        return item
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
