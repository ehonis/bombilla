import EditorCore
import Foundation

/// Which finished files show a cut that is another one by now, for all of them at once: the list of
/// exports is read when it changed, and each project once.
public final class CutSweep: @unchecked Sendable {
    public struct Answer: Equatable, Sendable {
        /// Files as they are now; "" for one that is not there. One whose disk does not answer is not among them.
        public var marks: [String: String]
        /// By path: how the file was exported. Only those whose film changed since.
        public var changed: [String: ExportRecord]
    }

    private let book: ExportBook, reads: PatientReads, lock = NSLock()
    private var kept: (stamp: Date?, index: ExportBook.Index)?
    private struct Seen: Equatable { var marks: [String: String], project: String?, revision: Int?, stamp: Date? }
    private var last: (seen: Seen, at: Date, answer: Answer)?

    public init(_ book: ExportBook, reads: PatientReads = .shared) { (self.book, self.reads) = (book, reads) }

    private func index() -> ExportBook.Index {
        lock.withLock {
            // Read after its stamp: what is added in between is seen the next time.
            let stamp = book.stamp
            if let kept, stamp != nil, kept.stamp == stamp { return kept.index }
            let new = book.index()
            kept = (stamp, new)
            return new
        }
    }

    /// `open` is the project in the window, at this revision; another one is read from its folder.
    /// Nothing is worked out again while all of it is as it was. Only a closed project is asked
    /// now and then, since another window can cut it.
    public func look(at files: Set<String>, open: Project?, revision: Int? = nil) async -> Answer {
        let marks = await reads.each(files.filter { !$0.isEmpty }) { (try? Editor.mark(URL(fileURLWithPath: $0))) ?? "" }
        let seen = Seen(marks: marks, project: open?.id.raw, revision: revision, stamp: book.stamp)
        if let last = lock.withLock({ last }), revision != nil, last.seen == seen, Date().timeIntervalSince(last.at) < 5 { return last.answer }
        let index = index()
        var records: [String: ExportRecord] = [:]
        for (file, mark) in marks { records[file] = index.record(of: file, mark: mark) }
        let closed = Set(records.values.filter { $0.project != open?.id.raw }.compactMap(\.package))
        let there = await reads.each(closed) { ProjectStore.peek(at: URL(fileURLWithPath: $0)) }
        // Most files are of one film in one version: that is worked out once.
        var digests: [String: String] = [:], changed: [String: ExportRecord] = [:]
        for (file, r) in records {
            guard let now = r.project == open?.id.raw ? open : r.package.flatMap({ there[$0] }), now.id.raw == r.project, let film = r.film(in: now) else { continue }
            let key = "\(r.project) \(film.version?.raw ?? "") \(r.project == open?.id.raw ? "" : r.package ?? "")"
            let digest = digests[key] ?? (try? film.renderDigest())
            digests[key] = digest
            if digest != r.digest { changed[file] = r }
        }
        let answer = Answer(marks: marks, changed: changed)
        lock.withLock { last = (seen, Date(), answer) }
        return answer
    }
}
