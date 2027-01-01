import EditorCore
import EditorKit
import SwiftUI

struct ShareExport: Identifiable, Equatable {
    let id: String, path: String, date: Date

    init?(_ job: JobCenter.Info) {
        guard job.kind == "export", job.state == .done, let file = job.result?["path"]?.stringValue else { return nil }
        (id, path, date) = (job.id, file, job.finished ?? job.started)
    }

    static func answer(_ facts: JSONValue) throws -> String {
        guard let w = facts["width"]?.doubleValue, let h = facts["height"]?.doubleValue,
              let frames = facts["frames"]?.doubleValue, frames > 0 else {
            throw EditorError(.invalid, "The file has no readable video frames.")
        }
        let match = facts["project"]?["durationMatches"]?.boolValue
        let duration = match.map { $0 ? "Length matches the open film." : "Length differs from the open film." }
        let fps = facts["frameRate"]?.doubleValue.map { "\($0.formatted()) fps" }
        let audio = facts["audio"]?["codec"]?.stringValue?.uppercased() ?? "No audio"
        let lines = ["\(w.formatted(.number.grouping(.never))) × \(h.formatted(.number.grouping(.never)))", fps, facts["codec"]?.stringValue, audio, "\(frames.formatted()) frames"]
        return [duration, lines.compactMap { $0 }.joined(separator: " · ")].compactMap { $0 }.joined(separator: "\n")
    }
}

extension ShareProblem {
    static func export(_ why: String) -> Self {
        let reason = why.lowercased()
        let remedy = if reason.contains("space") {
            "Not enough space. Choose another folder or free up space."
        } else if reason.contains("folder") || reason.contains("permission") {
            "Can’t write the film. Choose another folder and try again."
        } else if reason.contains("original") || reason.contains("missing") {
            "Can’t find the footage. Reconnect the originals and export again."
        } else {
            "Export failed. Check the preset and output folder, then try again."
        }
        return Self(remedy, why)
    }
}

struct ShareExportRow: View {
    var model: ExportModel
    let export: ShareExport
    var inDraft: String?
    @State private var checking = false
    @State private var answer: String?
    @State private var problem: ShareProblem?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text((export.path as NSString).lastPathComponent).fontWeight(.medium)
                    .lineLimit(1).truncationMode(.middle).help(export.path)
                Spacer()
                Text(export.date.formatted(date: .omitted, time: .shortened)).quiet(11)
            }
            HStack(spacing: 6) {
                Button("Reveal") { model.reveal(export.path) }.soft()
                Button(checking ? "Checking…" : "Verify") { verify() }.soft().disabled(checking)
                Spacer(minLength: 0)
                if let inDraft, model.hasDraft(inDraft, export.path) { Button("Go to draft") { model.toDraft(inDraft) }.soft() }
                else { Button("Post this…") { model.post(export.path) }.soft() }
            }
            if let problem { ShareFailure(problem: problem) }
            if let answer { Text(answer).quiet().fixedSize(horizontal: false, vertical: true) }
        }
        .padding(10).background(Color(Theme.raised), in: .rect(cornerRadius: Theme.paneRadius))
    }

    private func verify() {
        (checking, answer, problem) = (true, nil, nil)
        Task {
            defer { checking = false }
            do { answer = try await model.verify(export.path) }
            catch { problem = ShareProblem("Can’t verify this video. Locate the file or export it again.", error) }
        }
    }
}
