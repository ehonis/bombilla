import EditorCore
import EditorKit
import Posting
import SwiftUI

/// Which files in the drafts show a cut that is another one by now. It only says so: what may be
/// posted stays with the rules of the post.
@MainActor @Observable
final class CutWatch {
    /// By path: how the file was exported. Only those whose film changed since.
    private(set) var changed: [String: ExportRecord] = [:]
    @ObservationIgnored private let book: ExportBook
    /// The open project, and the revision it is at.
    @ObservationIgnored var film: () -> (Project, Int)? = { nil }
    @ObservationIgnored private var last: Seen?
    @ObservationIgnored private var at = Date.distantPast

    private struct Seen: Equatable, Sendable { var files: [String: String], project: String?, revision: Int?, stamp: Date? }

    init(_ book: ExportBook) { self.book = book }

    /// Looks again when a file, the cut or the list of exports is another one. A project that is
    /// closed can only be cut in another window, so that is asked now and then.
    func look(at files: Set<String>) async {
        let film = film(), book = book, last = last, old = Date().timeIntervalSince(at) > 5
        let found = await Task.detached { () -> (Seen, [String: ExportRecord])? in
            var marks: [String: String] = [:]
            for f in files where !f.isEmpty { marks[f] = (try? Editor.fingerprint(URL(fileURLWithPath: f))) ?? "" }
            let now = Seen(files: marks, project: film?.0.id.raw, revision: film?.1, stamp: book.stamp)
            guard now != last || old else { return nil }
            var out: [String: ExportRecord] = [:]
            for f in marks.keys { out[f] = book.outdated(f, open: film?.0) }
            return (now, out)
        }.value
        guard let found else { return }
        (self.last, at) = (found.0, Date())
        if changed != found.1 { changed = found.1 }
    }
}

/// One line wherever a draft is about to go out with an older cut.
struct StaleLine: View {
    let record: ExportRecord
    let export: ExportModel
    /// The post that gets the new file.
    let post: String
    /// The path the post has, which can be another than the one it was exported to.
    let file: String
    /// Names the film, where several are on the page.
    var title: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "clock.arrow.circlepath").foregroundStyle(Color(Theme.quiet))
            VStack(alignment: .leading, spacing: 2) {
                Text(title.map { "“\($0)”: the film changed after this export." } ?? "The film changed after this export.").fixedSize(horizontal: false, vertical: true)
                if let why = export.whyNotAgain(record) { Text(why).quiet(11).fixedSize(horizontal: false, vertical: true) }
            }
            if export.whyNotAgain(record) == nil {
                Button("Export again") { export.again(record, into: post, over: file) }.soft().fixedSize()
                    .disabled(!export.canExportAgain)
                    .help("Exports the cut as it is now with the same preset and puts it in this post. You look at it again before it goes out.")
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// Above the buttons that send: which of these films were cut differently since.
struct StaleLines: View {
    var model: PostModel
    let sight: LastSight, export: ExportModel

    var body: some View {
        // One for each post and file, in the order of the sheet.
        let rows = sight.rows.enumerated().filter { i, r in
            model.cuts.changed[r.file.path] != nil && !sight.rows[..<i].contains { $0.post.id == r.post.id && $0.file.path == r.file.path }
        }.map(\.element)
        if rows.count > 2 {
            Text("\(rows.count) of these films changed after their export. Go back to export them again.").fixedSize(horizontal: false, vertical: true)
        } else {
            ForEach(rows, id: \.part.id) { r in
                StaleLine(record: model.cuts.changed[r.file.path]!, export: export, post: r.post.id, file: r.file.path, title: rows.count > 1 || sight.posts.count > 1 ? r.post.title : nil)
            }
        }
    }
}
