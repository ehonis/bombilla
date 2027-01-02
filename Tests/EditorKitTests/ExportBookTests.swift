@testable import EditorCore
import Foundation
import Testing
@testable import EditorKit

@Suite struct ExportBookTests {
    private func film(_ id: EntityID = "project_a") -> Project {
        let end = Time(seconds: 4)
        var p = Project(id: id, name: "Film", settings: .init(width: 320, height: 180, frameRate: .fps30, dynamicRange: .sdr))
        p.media = [MediaAsset(id: "shot", path: "/shot.mov", name: "Shot", fingerprint: "one", info: MediaInfo(duration: end, video: nil, audio: nil))]
        p.tracks = [Track(id: "main", kind: .main, name: "Main")]
        p.tracks[0].clips = [Clip(id: "c", asset: "shot", start: .zero, duration: end, sourceStart: .zero, sourceDuration: end)]
        return p
    }

    private func file(_ name: String, _ text: String, in dir: URL) throws -> URL {
        let u = dir.appendingPathComponent(name)
        try Data(text.utf8).write(to: u)
        return u
    }

    private func record(_ p: Project, _ u: URL, package: URL? = nil, date: Date = Date()) throws -> ExportRecord {
        ExportRecord(project: p, package: package, path: u.path, date: date, preset: "reel", format: nil, digest: try p.renderDigest(), fingerprint: try Editor.fingerprint(u), mark: try Editor.mark(u))
    }

    private func run(_ command: some EditorCommand, _ p: inout Project) throws {
        var c = command
        try c.prepare(in: p)
        try c.apply(to: &p)
    }

    /// The export whose film changed since, as the app finds it for the files on its pages.
    private func outdated(_ book: ExportBook, _ u: URL, open: Project?) async -> ExportRecord? { await CutSweep(book).look(at: [u.path], open: open).changed[u.path] }

    @Test func theLastTenOfEachProjectStayForTheNextSession() throws {
        let dir = tempDir(), a = film(), b = film("project_b")
        defer { try? FileManager.default.removeItem(at: dir) }
        for i in 0..<12 { try ExportBook(directory: dir).add(record(a, file("a\(i).mp4", "film \(i)", in: dir))) }
        try ExportBook(directory: dir).add(record(b, file("b.mp4", "other", in: dir)))
        // The same place again: only the newest describes that file.
        try ExportBook(directory: dir).add(record(a, file("a11.mp4", "film 11 again", in: dir)))
        let book = ExportBook(directory: dir), names = book.recent(of: a.id.raw).map { ($0.path as NSString).lastPathComponent }
        #expect(names == (2...11).reversed().map { "a\($0).mp4" })
        #expect(book.recent(of: b.id.raw).count == 1)
        #expect(book.recent(of: a.id.raw)[0].preset == "reel")
        #expect(book.all(of: "../../settings").isEmpty)
    }

    @Test func aCutMadeAfterTheExportMakesItsFileOld() async throws {
        let dir = tempDir(), p = film(), book = ExportBook(directory: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        let u = try file("film.mp4", "film", in: dir)
        try book.add(record(p, u))
        #expect(await outdated(book, u, open: p) == nil)
        var cut = p
        cut.tracks[0].clips[0].duration = Time(seconds: 2)
        #expect(await outdated(book, u, open: cut)?.path == u.path)
        // Moved by the person, it is still that export.
        let moved = dir.appendingPathComponent("renamed.mp4")
        try FileManager.default.moveItem(at: u, to: moved)
        #expect(await outdated(book, moved, open: cut)?.path == u.path)
        // A copy beside it is another file, though as large and as old.
        let copy = dir.appendingPathComponent("copy.mp4")
        try FileManager.default.copyItem(at: moved, to: copy)
        try FileManager.default.setAttributes([.modificationDate: try #require(FileManager.default.attributesOfItem(atPath: moved.path)[.modificationDate])], ofItemAtPath: copy.path)
        #expect(try Editor.fingerprint(copy) == Editor.fingerprint(moved))
        let found = book.record(of: copy.path)
        #expect(found == nil)
        // A file Bombilla did not make says nothing, at the old place too.
        let other = try file("film.mp4", "somebody else's film", in: dir)
        #expect(book.record(of: other.path) == nil)
        #expect(await outdated(book, other, open: cut) == nil)
        #expect(await outdated(book, dir.appendingPathComponent("none.mp4"), open: cut) == nil)
    }

    @Test func aFileIsComparedWithTheVersionItWasMadeFrom() async throws {
        let dir = tempDir(), book = ExportBook(directory: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        var p = film()
        p.versions = [Version(id: "v1", name: "Long", state: p.versionState), Version(id: "v2", name: "Short", state: p.versionState)]
        p.version = "v1"
        let u = try file("long.mp4", "long", in: dir)
        try book.add(record(p, u))
        #expect(book.record(of: u.path)?.versionName == "Long")
        // Over to the other version, and a cut there.
        var other = try #require(p.showing("v2"))
        #expect(other.version == "v2")
        other.tracks[0].clips[0].duration = Time(seconds: 1)
        #expect(await outdated(book, u, open: other) == nil)
        #expect(book.record(of: u.path)?.isShown(in: other) == false)
        // A cut in its own.
        p.tracks[0].clips[0].duration = Time(seconds: 1)
        #expect(await outdated(book, u, open: p) != nil)
        #expect(book.record(of: u.path)?.isShown(in: p) == true)
    }

    @Test func aFormatThatLeftThingsOpenComesBackOverAPresetThatFilledThem() {
        let film = ProjectSettings(width: 320, height: 180, frameRate: .fps30, dynamicRange: .hlg)
        let was = ExportPreset(videoCodec: .hevc)
        let now = ExportPreset(width: 1920, height: 1080, frameRate: .fps60, dynamicRange: .sdr, videoCodec: .hevc, videoBitrateMbps: 5)
        let again = was.filled(where: now, for: film)
        #expect(again.settings(for: film) == film && again.videoBitrateMbps == ExportPreset.usualMbps)
        #expect(again.width == 320 && again.height == 180 && again.frameRate == .fps30 && again.dynamicRange == .hlg)
        // Where the preset leaves it open too, nothing is fixed.
        #expect(was.filled(where: was, for: film) == was)
        // What was said stays.
        #expect(now.filled(where: was, for: film) == now)
    }

    @Test func aClosedProjectIsReadFromItsFolder() async throws {
        struct NoProbe: MediaProber { func probe(_ url: URL) async throws -> MediaInfo { MediaInfo(duration: .zero, video: nil, audio: nil) } }
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let editor = Editor(settings: try UserSettingsStore(directory: dir), prober: NoProbe()), book = ExportBook(directory: dir)
        let session = try await editor.createProject(at: dir.appendingPathComponent("Film").path, name: "Film", settings: film().settings)
        let u = try file("film.mp4", "film", in: dir)
        try book.add(record(await session.project, u, package: session.url))
        try await editor.closeProject()
        #expect(await outdated(book, u, open: nil) == nil)
        #expect(await outdated(book, u, open: film()) == nil)
        let again = try await editor.openProject(at: session.url.path)
        let main = await again.project.tracks[0].id
        _ = try await again.apply([SetTrack(id: main, solo: true)])
        // Open somewhere, its folder alone does not tell.
        #expect(await outdated(book, u, open: nil) == nil)
        try await editor.closeProject()
        #expect(await outdated(book, u, open: nil) != nil)
    }

    @Test func aRemovedVersionIsNotTakenForAnother() throws {
        let dir = tempDir(), before = film()
        defer { try? FileManager.default.removeItem(at: dir) }
        let u = try file("film.mp4", "film", in: dir), first = try record(before, u)
        var p = before
        try run(AddVersion(), &p)
        let second = try record(p, u), b = try #require(p.version), a = try #require(p.versions.first { $0.id != b }?.id)
        // From before there were versions, it is of the first of them.
        #expect(first.isShown(in: try #require(p.showing(a))) && !first.isShown(in: p) && second.isShown(in: p))
        // Three of them, and the one of the film goes.
        try run(AddVersion(), &p)
        try run(RemoveVersion(id: b), &p)
        #expect(!second.isShown(in: p) && second.film(in: p) == nil && !second.changed(at: p))
        // With one left it is known which.
        try run(RemoveVersion(id: a), &p)
        #expect(p.versions.isEmpty && !second.isShown(in: p) && !second.changed(at: p))
    }

    /// B7a: of two versions one is removed. The film of the one that is left goes on, the other's does not, also
    /// once there are versions again and after the project was stored.
    @Test(arguments: [false, true]) func theVersionThatIsLeftKeepsItsFilms(firstStays: Bool) throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var p = film()
        let u = try file("film.mp4", "film", in: dir), early = try record(p, u)
        try run(AddVersion(), &p)
        let a = p.versions[0].id, b = p.versions[1].id, ofB = try record(p, u)
        if firstStays { try run(SwitchVersion(id: a), &p) }
        try run(RemoveVersion(id: firstStays ? b : a), &p)
        #expect(p.versions.isEmpty && p.version == nil && p.lastVersion == (firstStays ? a : b))
        // No edit: the digest is as it was.
        #expect(try p.renderDigest() == early.digest)
        func right(_ p: Project) throws -> Bool {
            let now = try record(p, u)
            return early.isShown(in: p) == firstStays && ofB.isShown(in: p) != firstStays && now.isShown(in: p) && !now.changed(at: p)
        }
        #expect(try right(p))
        p = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        #expect(try right(p))
        let alone = try record(p, u)
        try run(AddVersion(), &p)
        #expect(p.lastVersion == nil && p.versions[0].id == (firstStays ? a : b) && !early.isShown(in: p) && !ofB.isShown(in: p) && !alone.isShown(in: p))
        try run(SwitchVersion(id: p.versions[0].id), &p)
        #expect(try right(p) && alone.isShown(in: p))
    }

    /// B7a: an id that reads as the one of the first version would make another version's film this one's. A journal
    /// from before that holds one opens as it was.
    @Test func anIdThatReadsAsTheFirstVersionsIsRefused() async throws {
        var p = film()
        let before = p
        #expect { try run(AddVersion(id: "cut_before"), &p) } throws: { ($0 as? EditorError)?.message.contains("choose another or leave it out") == true }
        #expect(p == before)
        try run(AddVersion(id: "before_cut"), &p)
        #expect(p.versions.map(\.id) == ["before_cut_before", "before_cut"])

        let dir = tempDir(), url = dir.appendingPathComponent("p.bombilla"), journal = url.appendingPathComponent("journal.jsonl")
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try EditorSession.create(at: url, project: before)
        try await s.apply([AddVersion(id: "cut_earlier")])
        await s.abandonForTesting()
        let text = try String(contentsOf: journal, encoding: .utf8)
        #expect(text.contains("cut_earlier"))
        try text.replacingOccurrences(of: "cut_earlier", with: "cut_before").write(to: journal, atomically: true, encoding: .utf8)
        let old = try await EditorSession.open(at: url)
        #expect(await old.project.versions.map(\.id) == ["cut_before_before", "cut_before"])
        #expect(await old.project.version == "cut_before")
        try await old.close()
    }

    /// B7c: an id can be used again once its version is gone. The film of the first is not one of the second.
    @Test func anIdUsedTwiceIsAnotherFilm() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let u = try file("film.mp4", "film", in: dir), url = dir.appendingPathComponent("p.bombilla"), s = try EditorSession.create(at: url, project: film())
        let early = try record(await s.project, u)
        // What a caller sends for its second identity does not count.
        let add = StoredCommand(name: "version.add", args: .object(["id": .string("chosen"), "idSeed": .string("sent")]))
        try await s.applyStored([add])
        let first = await s.project, a = first.versions[0].id, ofFirst = try record(first, u)
        #expect(first.versions[0].made == nil && first.versions[1].made != nil && first.versions[1].made != "sent" && ofFirst.isShown(in: first))
        // Undone and done again it is the same one.
        func shown(_ rs: ExportRecord...) async -> [Bool] { let now = await s.project; return rs.map { $0.isShown(in: now) } }
        try await s.undo()
        #expect(await shown(early, ofFirst) == [true, false])
        try await s.redo()
        #expect(await s.project == first)
        // Taken out, and then undone, and each time made once more with that id.
        try await s.apply([SwitchVersion(id: a), RemoveVersion(id: "chosen")])
        #expect(await shown(early, ofFirst) == [true, false])
        try await s.applyStored([add])
        let second = await s.project, ofSecond = try record(second, u)
        for _ in 0..<3 { try await s.undo() }
        try await s.applyStored([add])
        let third = await s.project
        for (now, others) in [(second, [ofFirst]), (third, [ofFirst, ofSecond])] {
            #expect(now.version == "chosen" && now.versions.map(\.id) == first.versions.map(\.id))
            for r in others { #expect(!r.isShown(in: now) && r.film(in: now) == nil && !r.changed(at: now)) }
            #expect(try record(now, u).isShown(in: now) && early.isShown(in: try #require(now.showing(a))))
        }
        // One that is left of several is still itself, also once there are several again, and read from its files.
        let ofThird = try record(third, u)
        try await s.apply([RemoveVersion(id: a)])
        #expect(await shown(ofThird, ofSecond, early) == [true, false, false])
        try await s.apply([AddVersion(id: "more"), SwitchVersion(id: "chosen")])
        #expect(await shown(ofThird, ofSecond) == [true, false])
        let there = await s.project
        await s.abandonForTesting()
        let again = try await EditorSession.open(at: url)
        #expect(await again.project == there)
        try await again.close()
        // The digest is of what is seen, not of when a version was made.
        #expect(try second.renderDigest() == third.renderDigest())
    }

    /// B7c: what was made before versions had a second identity goes on as it was.
    @Test func aVersionFromBeforeKeepsItsFilms() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let u = try file("film.mp4", "film", in: dir)
        var p = film()
        try JSONDecoder().decode(AddVersion.self, from: Data(#"{"id":"old"}"#.utf8)).apply(to: &p)
        #expect(p.version == "old" && p.versions.allSatisfy { $0.made == nil })
        let text = String(decoding: try JSONEncoder().encode(record(p, u)), as: UTF8.self), r = try JSONDecoder().decode(ExportRecord.self, from: Data(text.utf8))
        #expect(!text.contains("made") && r.isShown(in: p))
        try run(SwitchVersion(id: p.versions[0].id), &p)
        try run(RemoveVersion(id: "old"), &p)
        try run(AddVersion(id: "old"), &p)
        #expect(!r.isShown(in: p))
    }

    @Test func aCopyOfTheProjectIsNotTheProject() throws {
        let dir = tempDir(), fm = FileManager.default, p = film()
        defer { try? fm.removeItem(at: dir) }
        let own = dir.appendingPathComponent("Film.bombilla"), copy = dir.appendingPathComponent("Film copy.bombilla"), moved = dir.appendingPathComponent("Moved.bombilla")
        for d in [own, copy] { try fm.createDirectory(at: d, withIntermediateDirectories: true); try Data("{}".utf8).write(to: d.appendingPathComponent("project.json")) }
        let r = try record(p, file("film.mp4", "film", in: dir), package: own)
        #expect(!r.isCopy(own) && r.isCopy(copy))
        // Moved, it is the same one still.
        try fm.moveItem(at: own, to: moved)
        #expect(!r.isCopy(moved))
    }

    @Test func aFilmMadeAgainGetsTheNextName() throws {
        let dir = tempDir(), p = film(), book = ExportBook(directory: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        func next(_ name: String) -> String { book.free(beside: dir.appendingPathComponent(name), of: p.id.raw).lastPathComponent }
        let one = try file("Film.mp4", "1", in: dir)
        #expect(next("Film.mp4") == "Film 2.mp4")
        let two = try file("Film 2.mp4", "2", in: dir)
        for u in [one, two] { try book.add(record(p, u)) }
        #expect(next("Film.mp4") == "Film 3.mp4" && next("Film 2.mp4") == "Film 3.mp4")
        // Deleted, its name still stands for that film, in a post for example.
        for u in [one, two] { try FileManager.default.removeItem(at: u) }
        #expect(next("Film.mp4") == "Film 3.mp4" && next("Film 2.mp4") == "Film 3.mp4")
        #expect(next("Trip 2026.mp4") == "Trip 2026 2.mp4")
    }

    @Test func tenDifferentFilesAndWhatDraftsHoldOutlastManyExports() throws {
        let dir = tempDir(), p = film(), book = ExportBook(directory: dir), posts = dir.appendingPathComponent("posts")
        defer { try? FileManager.default.removeItem(at: dir) }
        let draft = try file("draft.mp4", "in a draft", in: dir), sent = try file("sent.mp4", "was sent", in: dir)
        for u in [draft, sent] { try book.add(record(p, u)) }
        for i in 0..<9 { try book.add(record(p, file("\(i).mp4", "film \(i)", in: dir))) }
        try FileManager.default.createDirectory(at: posts, withIntermediateDirectories: true)
        for (name, u, state) in [("post_a", draft, "draft"), ("post_b", sent, "posted")] {
            let part = ["file": u.path, "fingerprint": try Editor.mark(u), "state": state]
            try JSONSerialization.data(withJSONObject: ["parts": [part]]).write(to: posts.appendingPathComponent(name + ".json"))
        }
        // One place again and again, as somebody does who looks at a film after each cut.
        let same = try record(p, file("same.mp4", "again", in: dir))
        for i in 0..<130 {
            var r = same
            (r.id, r.date) = ("export_\(i)", Date(timeIntervalSinceNow: Double(i)))
            try book.add(r)
        }
        let names = book.recent(of: p.id.raw).map { ($0.path as NSString).lastPathComponent }
        #expect(names == ["same.mp4"] + (0...8).reversed().map { "\($0).mp4" })
        #expect(book.record(of: draft.path) != nil && book.record(of: sent.path) == nil)
        #expect(book.all(of: p.id.raw).count < 115)
    }

    /// 40 files of 30 projects, each with a full list: what a long queue asks several times a second.
    @Test func timedALongQueueIsLookedOverAtOnce() async throws {
        let dir = tempDir(), book = ExportBook(directory: dir), fm = FileManager.default
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: book.folder, withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.dateEncodingStrategy = .millisecondsSince1970
        var files = Set<String>()
        for n in 0..<30 {
            let p = film(EntityID("project_\(n)"))
            var all: [ExportRecord] = []
            for i in 0..<100 {
                let u = dir.appendingPathComponent("\(n)-\(i % 10).mp4")
                if i < 10 { try Data("film \(n) \(i)".utf8).write(to: u) }
                if i == 0 || (i == 1 && n < 10) { files.insert(u.path) }
                all.append(try record(p, u))
            }
            try e.encode(all).write(to: book.folder.appendingPathComponent(p.id.raw + ".json"))
        }
        var cut = film("project_0")
        cut.tracks[0].clips[0].duration = Time(seconds: 1)
        let sweep = CutSweep(book), clock = ContinuousClock()
        var first = CutSweep.Answer(marks: [:], changed: [:])
        let cold = await clock.measure { first = await sweep.look(at: files, open: cut, revision: 1) }
        #expect(files.count == 40 && first.marks.count == 40 && first.changed.count == 2)
        // A cut: nothing but that film is worked out again.
        let warm = await clock.measure { _ = await sweep.look(at: files, open: cut, revision: 2) }
        #expect(warm < .milliseconds(100) && cold < .seconds(1), "\(cold) then \(warm)")
        print("sweep: \(cold) then \(warm)")
    }

    @Test func timedADiskThatDoesNotAnswerIsGivenUp() async throws {
        let reads = PatientReads(patience: 0.3), clock = ContinuousClock()
        let wakes = Date().addingTimeInterval(1.2)
        let read: @Sendable (String) -> String? = { path in
            if path.hasPrefix("/Volumes/Gone/") { Thread.sleep(until: wakes) }
            return path
        }
        var got: [String: String] = [:]
        let first = await clock.measure { got = await reads.each(["/Volumes/Gone/a.mp4", "/Volumes/Gone/b.mp4", "/Volumes/There/c.mp4", "/d.mp4"], read) }
        #expect(Set(got.keys) == ["/Volumes/There/c.mp4", "/d.mp4"] && first < .milliseconds(900), "\(first)")
        // Not asked again while it is silent, and back once it answered.
        let second = await clock.measure { got = await reads.each(["/Volumes/Gone/a.mp4"], read) }
        #expect(got.isEmpty && second < .milliseconds(150), "\(second)")
        try await Task.sleep(for: .milliseconds(1400))
        got = await reads.each(["/Volumes/Gone/a.mp4"], read)
        #expect(got.count == 1)
    }

    /// S8: each late question takes back only its own mark, and one that was answered leaves none.
    @Test func timedAnAnswerThatCameLeavesNoDiskLate() async throws {
        let reads = PatientReads(patience: 0.4), slow = Date().addingTimeInterval(1.5)
        let first = Task { await reads.ask("d") { Thread.sleep(until: slow); return 1 } }
        try await Task.sleep(for: .milliseconds(150))
        // Asked before the first was late, and answered at once.
        #expect(await reads.ask("d") { 2 } == 2)
        #expect(await first.value == nil)
        // The disk is silent for the first. The second one's time is over too by now, and changes nothing.
        try await Task.sleep(for: .milliseconds(450))
        #expect(await reads.ask("d") { 3 } == nil)
        try await Task.sleep(until: .now + .seconds(max(0, slow.timeIntervalSinceNow) + 0.2))
        #expect(await reads.ask("d") { 4 } == 4)
        // Two are late, and one of them is answered: the disk still is.
        let now = Date()
        let long = Task { await reads.ask("e") { Thread.sleep(until: now.addingTimeInterval(1.6)); return 5 } }
        let short = Task { await reads.ask("e") { Thread.sleep(until: now.addingTimeInterval(0.8)); return 6 } }
        #expect(await long.value == nil)
        #expect(await short.value == nil)
        try await Task.sleep(until: .now + .seconds(max(0, now.addingTimeInterval(1.1).timeIntervalSinceNow)))
        #expect(await reads.ask("e") { 7 } == nil)
    }

    @Test func anotherFileInItsPlaceIsNotTheOneThatWasShown() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let u = try file("film.mp4", "film", in: dir), shown = ShownFile(path: u.path, mark: try Editor.mark(u)), listed = ShownFile(path: u.path, mark: try Editor.fingerprint(u))
        #expect(shown.isItself && listed.isItself)
        // As large and as old, but another one: a post tells the two apart.
        let time = try #require(FileManager.default.attributesOfItem(atPath: u.path)[.modificationDate]), other = try file("other.mp4", "mlif", in: dir)
        try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: other.path)
        _ = try FileManager.default.replaceItemAt(u, withItemAt: other, options: .usingNewMetadataOnly)
        #expect(!shown.isItself)
        _ = try file("film.mp4", "a longer one", in: dir)
        #expect(!listed.isItself)
        try FileManager.default.removeItem(at: u)
        #expect(!shown.isItself && !listed.isItself)
    }
}
