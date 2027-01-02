import CryptoKit
import Foundation

extension Project {
    /// Media on the timeline as it is now.
    public var mediaOnTimeline: [MediaAsset] {
        let used = Set(tracks.flatMap { $0.clips.map(\.asset) })
        return media.filter { used.contains($0.id) }
    }

    /// Compare the film across edits, undo and reopen. Keep new fields by
    /// default. Only leave out things the picture and sound never read.
    public func renderDigest() throws -> String {
        var p = self
        p.name = ""
        (p.plan, p.planTarget, p.comments, p.transcripts) = ([], nil, [], [])
        (p.versions, p.version, p.lastVersion, p.lastMade, p.accent) = ([], nil, nil, nil, nil)
        p.media = mediaOnTimeline
        for i in p.media.indices {
            (p.media[i].name, p.media[i].marks, p.media[i].credit, p.media[i].info.recorded) = ("", nil, nil, nil)
            // The fingerprint tells the file, wherever it is now.
            if !p.media[i].fingerprint.isEmpty { p.media[i].path = "" }
        }
        // Nothing of an empty track is seen or heard, except that its solo silences the others.
        p.tracks.removeAll { $0.clips.isEmpty && !$0.solo }
        // A layer can time an animation to a marker.
        let linked = Set(p.media.flatMap { $0.layer?.params.compactMap(\.marker) ?? [] })
        p.markers.removeAll { !linked.contains($0.id) }
        for i in p.markers.indices { p.markers[i].name = "" }
        let used = Set(p.media.map(\.id))
        p.covers.removeAll { !used.contains($0.asset) }
        for i in p.covers.indices { p.covers[i].name = "" }
        var looksInUse = Set<EntityID>()
        for t in p.tracks.indices {
            p.tracks[t].name = ""
            p.tracks[t].locked = false
            if let look = p.tracks[t].look { looksInUse.insert(look) }
            for c in p.tracks[t].clips.indices {
                if let look = p.tracks[t].clips[c].look { looksInUse.insert(look) }
                p.tracks[t].clips[c].card = nil
                p.tracks[t].clips[c].anchor = nil
            }
        }
        p.looks.removeAll { !looksInUse.contains($0.id) }
        for i in p.looks.indices { p.looks[i].name = "" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return Data(SHA256.hash(data: try encoder.encode(p))).base64EncodedString()
    }
}
