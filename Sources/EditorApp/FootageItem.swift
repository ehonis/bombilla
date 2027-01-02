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
    /// The disk has not said yet where this file of the project is.
    var isSought: Bool { source == nil && asset.layer == nil && local == nil && place != .missing }
    /// There is a file to open large.
    var plays: Bool { source?.problem == nil && place != .missing }
    var recordedTime: String {
        guard recorded > 0 else { return "Recording time unknown" }
        return Date(timeIntervalSince1970: recorded).formatted(date: .abbreviated, time: .shortened)
    }

    var format: String {
        guard let v = asset.info.video, v.width > 0 else { return sound ? "Sound" : "" }
        var facts = ["\(v.width) × \(v.height)"]
        if v.frameRate > 0 { facts.append("\(v.frameRate.formatted()) fps") }
        if !v.codec.isEmpty { facts.append(v.codec.uppercased()) }
        if let depth = v.bitDepth { facts.append("\(depth)-bit") }
        if let t = v.transfer {
            facts.append(t.contains("HLG") ? "HDR (HLG)" : t.contains("2084") ? "HDR (PQ)" : t == "HDR" ? t : "SDR")
        }
        return facts.joined(separator: " · ")
    }

    var about: String {
        if let source {
            if let reason = source.problem { return reason.capitalizedFirst }
            return (source.inProject ? "Imported" : "New") + " · " + CardView.size(source.megabytes)
        }
        if place == .missing { return "Missing file" }
        if place == .preview { return "Using preview" }
        if let layerType { return layerType }
        let kind = asset.isImage ? "Picture" : sound ? "Sound" : "Video"
        return kind + (used ? "" : " · Unused")
    }

    /// "0:12", "1:02:05".
    static func clock(_ seconds: Double) -> String {
        let s = max(1, Int(seconds.rounded())), m = s / 60
        return m < 60 ? String(format: "%d:%02d", m, s % 60) : String(format: "%d:%02d:%02d", m / 60, m % 60, s % 60)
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
        case recorded = "Recorded", name = "Name", reverseName = "Name Z–A", length = "Length"

        func before(_ a: FootageItem, _ b: FootageItem) -> Bool {
            if self == .recorded, (a.asset.layer == nil) != (b.asset.layer == nil) { return a.asset.layer == nil }
            if self == .reverseName { return a.name.localizedStandardCompare(b.name) == .orderedDescending }
            if self == .recorded, a.recorded != b.recorded { return a.recorded < b.recorded }
            if self == .length, a.length != b.length { return a.length > b.length }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}
