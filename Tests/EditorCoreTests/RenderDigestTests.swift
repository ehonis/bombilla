@testable import EditorCore
import Foundation
import Testing

@Suite struct RenderDigestTests {
    private func film() -> Project {
        var p = Project(id: "project", name: "Film", settings: .init(width: 320, height: 180, frameRate: .fps30, dynamicRange: .sdr))
        let end = Time(seconds: 4)
        let info = MediaInfo(duration: end, video: nil, audio: nil)
        p.media = [MediaAsset(id: "shot", path: "/shot.mov", name: "Shot", fingerprint: "one", info: info),
                   MediaAsset(id: "title", path: "", name: "Title", fingerprint: "", info: info, kind: .layer)]
        p.media[1].layer = CodeLayer(engine: .text, output: .still, params: [LayerParam("text", .text, .text("Before"))])
        p.tracks = [Track(id: "main", kind: .main, name: "Main"), Track(id: "over", kind: .overlay, name: "Over")]
        for i in p.tracks.indices {
            p.tracks[i].clips = [Clip(id: EntityID("c\(i)"), asset: p.media[i].id, start: .zero, duration: end, sourceStart: .zero, sourceDuration: end)]
        }
        p.looks = [Look(id: "look", name: "Warm")]
        p.tracks[0].look = "look"
        return p
    }

    @Test func notesUnusedFootageAndOtherVersionsSurviveAReopenWithoutChangingTheFilm() throws {
        var p = film()
        let digest = try p.renderDigest()
        p.plan = [PlanCard(id: "card", what: "Ridge")]
        p.planTarget = Time(seconds: 10)
        p.tracks[0].clips[0].card = "card"
        p.comments = [Comment(id: "note", time: .zero, text: "Keep")]
        p.markers = [Marker(id: "beat", time: .zero, name: "Start")]
        p.media[0].marks = TimeRange(start: .zero, duration: Time(seconds: 1))
        p.media[0].name = "New name"
        p.media[0].credit = Credit(author: "Camera")
        p.media.append(MediaAsset(id: "unused", path: "/other.mov", name: "Other", fingerprint: "two", info: p.media[0].info))
        p.versions = [Version(id: "other", name: "Other", state: p.versionState)]
        p.versions[0].state.tracks[0].clips.removeAll()
        let reopened = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        #expect(try reopened.renderDigest() == digest)
    }

    @Test func trimGradeCoverTitleReplacementAndSoundEachChangeTheFilm() throws {
        let p = film(), digest = try p.renderDigest()
        func changes(_ edit: (inout Project) -> Void) throws -> Bool {
            var q = p
            edit(&q)
            return try q.renderDigest() != digest
        }
        #expect(try changes { $0.tracks[0].clips[0].duration = Time(seconds: 2) })
        #expect(try changes { $0.looks[0].exposure = 10 })
        #expect(try changes { $0.covers = [Cover(id: "box", name: "Box", asset: "shot", path: [Box(x: 0, y: 0, width: 0.3, height: 0.3)])] })
        #expect(try changes { $0.media[1].layer?.params[0].value = .text("After") })
        #expect(try changes { $0.media[0].fingerprint = "replacement" })
        #expect(try changes { $0.tracks[0].muted = true })
    }

    @Test func movingAMarkerUsedByALayerChangesTheFilm() throws {
        var p = film()
        var cue = LayerParam("cue", .time, .number(0))
        cue.marker = "beat"
        p.media[1].layer?.params.append(cue)
        p.markers = [Marker(id: "beat", time: .zero, name: "Start")]
        let digest = try p.renderDigest()
        p.markers[0].time = Time(seconds: 1)
        #expect(try p.renderDigest() != digest)
    }

    @Test func theSameFileElsewhereAndAnEmptyTrackLeaveTheFilmAsItWas() throws {
        var p = film()
        let digest = try p.renderDigest()
        p.media[0].path = "/Volumes/Card/shot.mov"
        #expect(try p.renderDigest() == digest)
        p.tracks.append(Track(id: "empty", kind: .audio, name: "Music"))
        #expect(try p.renderDigest() == digest)
        // Its solo silences the others, so that one is heard.
        p.tracks[2].solo = true
        #expect(try p.renderDigest() != digest)
        p.tracks[2].solo = false
        // Without a fingerprint only the path tells one file from another.
        p.media[0].fingerprint = ""
        let bare = try p.renderDigest()
        p.media[0].path = "/elsewhere.mov"
        #expect(try p.renderDigest() != bare)
    }
}
