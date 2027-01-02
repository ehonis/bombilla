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
    /// By path: what tells each file now; "" for one that is not there.
    private(set) var marks: [String: String] = [:]
    /// The open project, and the revision it is at.
    @ObservationIgnored var film: () -> (Project, Int)? = { nil }
    @ObservationIgnored private let sweep: CutSweep
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var told = 0

    init(_ book: ExportBook) { sweep = CutSweep(book) }

    func look(at files: Set<String>) async {
        asked += 1
        let turn = asked, film = film()
        let now = await sweep.look(at: files, open: film?.0, revision: film?.1 ?? -1)
        // One that took longer than the next does not take its answer back.
        guard turn > told else { return }
        told = turn
        if changed != now.changed { changed = now.changed }
        if marks != now.marks { marks = now.marks }
    }
}

/// One line wherever a draft is about to go out with an older cut.
struct StaleLine: View {
    let model: PostModel
    let export: ExportModel
    /// The post that gets the new file.
    let post: String
    /// The path the post has, which can be another than the one it was exported to.
    let file: String
    /// Names the film, where several are on the page.
    var title: String?

    var body: some View {
        // A row is drawn again on its own, also right after its film is no longer an older one.
        if let record = model.cuts.changed[file] { line(record) }
    }

    private func line(_ record: ExportRecord) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "clock.arrow.circlepath").foregroundStyle(Color(Theme.quiet))
            VStack(alignment: .leading, spacing: 2) {
                Text(title.map { "“\($0)”: the film changed after this export." } ?? "The film changed after this export.").fixedSize(horizontal: false, vertical: true)
                if let why = export.whyNotAgain(record) ?? export.refused[record.id] { Text(why).quiet(11).fixedSize(horizontal: false, vertical: true) }
            }
            if export.whyNotAgain(record) == nil {
                Button("Update video") { export.again(record, into: post, over: file) }.soft().fixedSize()
                    .disabled(!export.canExportAgain)
                    .help("Exports the cut as it is now with the same preset, as a new file, and puts it in this post. You look at it again before it goes out.")
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// Above the buttons that send: which of these films were cut differently since. They take their
/// room from the words above them and scroll in it, so the question and its buttons stay where they are.
struct StaleLines: View {
    var model: PostModel
    let sight: LastSight, export: ExportModel

    /// Its post, where there are several, and the file, where that post has more than one film.
    private func title(_ r: LastSight.Row) -> String? {
        let files = Set(sight.rows.filter { $0.post.id == r.post.id }.map(\.file.path)), name = r.post.title
        let words = [sight.posts.count > 1 && !name.isEmpty ? name : nil, files.count > 1 || (sight.posts.count > 1 && name.isEmpty) ? r.file.name : nil]
        let said = words.compactMap { $0 }.joined(separator: ", ")
        return said.isEmpty ? nil : said
    }

    var body: some View {
        // One for each post and file, in the order of the sheet.
        let rows = sight.rows.enumerated().filter { i, r in
            model.cuts.changed[r.file.path] != nil && !sight.rows[..<i].contains { $0.post.id == r.post.id && $0.file.path == r.file.path }
        }.map(\.element)
        if !rows.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if rows.count > 2 {
                        Text("\(rows.count) of these films changed after their export. Go back to update them.").fixedSize(horizontal: false, vertical: true)
                    } else {
                        ForEach(rows, id: \.part.id) { r in
                            StaleLine(model: model, export: export, post: r.post.id, file: r.file.path, title: title(r))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: rows.count == 2 ? 92 : 48)
        }
    }
}
