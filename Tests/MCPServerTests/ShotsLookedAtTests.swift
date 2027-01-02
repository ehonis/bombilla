import EditorCore
import EditorKit
import Foundation
import Testing

/// What was looked at is what goes in: this take with its range, of this very file.
extension ShotsToCutToolTests {
    private func relink(_ s: EditorSession, _ id: EntityID, to url: URL) async throws {
        let a = try await s.project.asset(id)
        try await s.apply([SetMediaPath(id: id, path: url.path, name: url.lastPathComponent, fingerprint: url.lastPathComponent, info: a.info)])
    }

    private func clips(_ s: EditorSession) async -> [Clip] { await s.project.tracks[0].clips }

    private func cut(_ s: EditorSession, _ from: Double, _ to: Double) async throws {
        try await s.apply([AttachToCard(card: "card", take: try await first(s), from: Time(seconds: from), to: Time(seconds: to))])
    }

    /// The id of the file stays through both, so the take alone would say that nothing changed.
    @Test func anotherFileUnderTheSameIdNeverGoesInUnseen() async throws {
        try await editor { e, dir in
            let s = try await film(e, dir, "p", files: ["first"])
            let shots = try await ShotsToCut.look(in: s), other = dir.appendingPathComponent("other.mov")
            try await relink(s, "first", to: other)
            #expect(try await shots.add(in: e) == nil)
            #expect(await clips(s).isEmpty)
            // Looked for again, it is not here.
            let error = await #expect(throws: EditorError.self) { try await call(e, "plan.addToCut") }
            #expect(error?.code == .notFound && error?.message.contains("other.mov") == true)
        }
    }

    @Test func anUndoneRelinkIsNotWhatWasSeen() async throws {
        try await editor { e, dir in
            let s = try await film(e, dir, "p", files: []), found = dir.appendingPathComponent("found.mov")
            try Data("x".utf8).write(to: found)
            try await relink(s, "first", to: found)
            let shots = try await ShotsToCut.look(in: s)
            try await s.undo()
            #expect(try await shots.add(in: e) == nil)
            #expect(await clips(s).isEmpty)
        }
    }

    /// A file that was missing, and is found while the others are looked for, is not left out.
    @Test func aFileThatWasFoundMeanwhileGoesInToo() async throws {
        try await editor { e, dir in
            let s = try await film(e, dir, "p", files: ["first"]), found = dir.appendingPathComponent("found.mov")
            try Data("x".utf8).write(to: found)
            try await s.apply([AddCard(what: "Two", id: "two"), AttachToCard(card: "two", media: "second")])
            var looks = 0
            let added = try await ShotsToCut.adding(in: s) { shots in
                looks += 1
                if looks == 1 { try await relink(s, "second", to: found) }
                return try await shots.add(in: e)
            }
            #expect(looks == 2 && added.away.isEmpty)
            #expect(await clips(s).map(\.asset) == ["first", "second"])
        }
    }

    /// Numbers and names are those of the project that was written.
    @Test func aCardInsertedBeforeTheOthersIsNoReasonToLookAgain() async throws {
        try await editor { e, dir in
            let s = try await film(e, dir, "p", files: ["first"])
            try await s.apply([AddCard(what: "Two", id: "two"), AttachToCard(card: "two", media: "second")])
            let shots = try await ShotsToCut.look(in: s)
            try await s.apply([AddCard(what: "Before", index: 0, id: "before"), UpdateCard(id: "card", what: "New words"), UpdateCard(id: "two", what: "Newer words")])
            let added = try #require(try await shots.add(in: e))
            #expect(added.shots.map(\.shot.number) == [2] && added.shots.first?.shot.card.what == "New words")
            #expect(added.away.map(\.number) == [3] && added.away.first?.card.what == "Newer words")
            // Nothing of the look is in the journal: undo, redo and a reopen give the same.
            let record = try #require(await s.history().last?.commands?.first), after = await s.project
            #expect(Set(record.args.objectValue?.keys.map { $0 } ?? []) == ["cards", "takes", "start", "idSeed"])
            try await s.undo()
            try await s.redo()
            #expect(await s.project == after)
            try await e.closeProject()
            #expect(await (try await e.openProject(at: s.url.path)).project == after)
        }
    }

    /// A lock is the answer at once, whatever else is being written.
    @Test func newWordsNeverHideALock() async throws {
        try await editor { e, dir in
            let s = try await film(e, dir, "p", files: ["first"]), main = await s.project.tracks[0].id
            try await s.apply([SetTrack(id: main, locked: true)])
            let shots = try await ShotsToCut.look(in: s)
            try await s.apply([UpdateCard(id: "card", what: "New words")])
            let error = await #expect(throws: EditorError.self) { _ = try await shots.add(in: e) }
            #expect(error?.code == .locked)
            // The same through the loop, in one look.
            var looks = 0
            let again = await #expect(throws: EditorError.self) {
                _ = try await ShotsToCut.adding(in: s) { shots in
                    looks += 1
                    try await s.apply([UpdateCard(id: "card", what: "Words \(looks)")])
                    return try await shots.add(in: e)
                }
            }
            #expect(again?.code == .locked && looks == 1)
        }
    }

    @Test func aTakeThatKeepsChangingEndsAfterThreeLooks() async throws {
        try await editor { e, dir in
            let s = try await film(e, dir, "p", files: ["first"])
            var looks = 0
            func adding(until last: Int) async throws -> ShotsToCut.Added {
                looks = 0
                return try await ShotsToCut.adding(in: s) { shots in
                    looks += 1
                    if looks <= last { try await cut(s, 1, 3 + Double(looks) / 10 + Double(last)) }
                    return try await shots.add(in: e)
                }
            }
            let error = await #expect(throws: EditorError.self) { _ = try await adding(until: 4) }
            #expect(error?.code == .conflict && error?.message.contains("plan.addToCut again") == true && looks == 3)
            #expect(await clips(s).isEmpty)
            // One that settles goes in as it is by then.
            let added = try await adding(until: 2)
            #expect(looks == 3 && added.shots.first?.shot.take.to == Time(seconds: 5.2))
            #expect(await clips(s).first?.sourceDuration == Time(seconds: 4.2))
        }
    }

    @Test func aCancelledTaskStopsLooking() async throws {
        try await editor { e, dir in
            let s = try await film(e, dir, "p", files: ["first"])
            let looks = Task {
                var looks = 0
                await #expect(throws: CancellationError.self) {
                    _ = try await ShotsToCut.adding(in: s) { shots in
                        looks += 1
                        withUnsafeCurrentTask { $0?.cancel() }
                        return try await shots.add(in: e)
                    }
                }
                return looks
            }
            #expect(await looks.value == 1)
            #expect(await clips(s).isEmpty)
        }
    }

    /// The button's list was true when it was pressed. With none of it left that is not an error of the plan.
    @Test func aListOfWhichNothingWaitsSaysSo() async throws {
        try await editor { e, dir in
            let s = try await film(e, dir, "p", files: ["first"])
            try await cut(s, 1, 1.01)
            try await s.apply([DetachFromCard(card: "card", takes: [try #require(await s.project.plan[0].takes.last?.id)])])
            let none = await #expect(throws: ShotsToCut.NoneWait.self) { _ = try await ShotsToCut.look(in: s, cards: ["card"], orFewer: true) }
            #expect(none?.unfit.map(\.reason) == [.tooShort])
        }
    }
}
