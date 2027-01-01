import EditorCore
import EditorKit
import Foundation

/// One entry in either browser. A remote path is never opened on this Mac.
struct FootageItem: Equatable {
    var asset: MediaAsset
    var local: String?
    var used = false
    var place: MediaPoolPanel.Place = .here
    var source: CardView.Row?

    var id: EntityID { asset.id }
    var name: String { asset.name }
    var length: Double { asset.isImage ? 0 : asset.info.duration.seconds }
    var recorded: Double {
        if let date = asset.info.recorded { return date }
        let stamp = asset.fingerprint.split(separator: "-").last
        return (stamp.flatMap { Double($0) } ?? 0) / 1000
    }
    var sound: Bool { asset.info.video == nil }
    var canMark: Bool { source == nil && asset.kind == .file && length > 0 }
    var missing: Bool { place != .here }
    var about: String {
        if let source {
            if source.problem != nil { return "Can’t read file" }
            return (source.inProject ? "Imported" : "New") + " · " + CardView.size(source.megabytes)
        }
        if place == .missing { return "Missing file" }
        if place == .preview { return "Using preview" }
        if asset.layer != nil { return asset.layer?.isNative == true ? "Text or shape" : "Made by code" }
        let kind = asset.isImage ? "Picture" : sound ? "Sound" : "Video"
        return kind + (used ? "" : " · Unused")
    }

    enum Filter: String, CaseIterable {
        case all = "All", video = "Video", sound = "Sound", pictures = "Pictures", unused = "Unused", missing = "Missing"

        func includes(_ item: FootageItem) -> Bool {
            switch self {
            case .all: true
            case .video: !item.sound && !item.asset.isImage && item.asset.layer == nil
            case .sound: item.sound
            case .pictures: item.asset.isImage
            case .unused: !item.used
            case .missing: item.missing
            }
        }
    }

    enum Order: String, CaseIterable {
        case recorded = "Recorded", name = "Name", length = "Length"

        func before(_ a: FootageItem, _ b: FootageItem) -> Bool {
            if self == .recorded, a.recorded != b.recorded { return a.recorded < b.recorded }
            if self == .length, a.length != b.length { return a.length > b.length }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}
