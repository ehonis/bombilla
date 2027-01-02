import EditorCore
import EditorKit
import MediaEngine
import SwiftUI

struct ShareExport: Identifiable, Equatable {
    let id: String, path: String, date: Date, project: String
    let renderDigest: String?

    func outdated(at current: String?) -> Bool { renderDigest.map { $0 != current } ?? false }

    init?(_ job: JobCenter.Info) {
        guard job.kind == "export", job.state == .done, let file = job.result?["path"]?.stringValue,
              let project = job.result?["projectId"]?.stringValue else { return nil }
        self.project = project
        renderDigest = job.result?["renderDigest"]?.stringValue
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
        let codec = facts["codec"]?.stringValue.map { code in
            switch code {
            case "hvc1", "hev1": "HEVC"
            case "avc1", "avc3": "H.264"
            case "apch", "apcn", "apcs", "apco": "ProRes"
            case "ap4h", "ap4x": "ProRes 4444"
            default: code
            }
        }
        let lines = ["\(w.formatted(.number.grouping(.never))) × \(h.formatted(.number.grouping(.never)))", fps, codec, audio, "\(frames.formatted()) frames"]
        return [duration, lines.compactMap { $0 }.joined(separator: " · ")].compactMap { $0 }.joined(separator: "\n")
    }
}

extension ShareProblem {
    static func export(_ why: String) -> Self {
        let reason = why.lowercased()
        // A remote job prefixes the writer's message with the Mac's name.
        func writerSays(_ start: String) -> Bool { reason.hasPrefix(start) || reason.contains(": " + start) }
        let remedy = if why == ExportEngine.cacheFull.message {
            "Not enough space to prepare the film. Free up space on this Mac."
        } else if why.hasSuffix(": " + ExportEngine.cacheFull.message) {
            "Not enough space to prepare the film. Free up space on the other Mac."
        } else if reason == "no space left" || reason == "no space left on device" {
            "Not enough space. Choose another folder or free up space."
        } else if reason == "no permission to write the export" || (reason.hasPrefix("folder /") && reason.hasSuffix(" does not exist")) {
            "Can’t write the film. Choose another folder and try again."
        } else if writerSays("couldn’t encode frame ") {
            "Couldn’t encode a frame. Try exporting again."
        } else if writerSays("couldn’t start encoding segment ") || writerSays("couldn’t finish encoding segment ") {
            "Couldn’t encode the video. Try exporting again."
        } else if reason.hasPrefix("the originals of ") {
            "Can’t find the footage. Reconnect the originals or use previews."
        } else if reason.hasPrefix("cannot reach ") || (!reason.contains("/") && reason.hasSuffix(" is not reachable over ssh")) {
            "Can’t reach the other Mac. Check its connection or export on this Mac."
        } else if reason.hasPrefix("/") && reason.hasSuffix(" exists; pass overwrite true to replace it (the old file goes to the trash)") {
            "A file already has this name. Choose another name or replace it."
        } else {
            "Export failed."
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
            if export.outdated(at: model.renderDigest) {
                ViewThatFits(in: .horizontal) {
                    HStack { warning }
                    VStack(alignment: .leading, spacing: 6) { warning }
                }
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

    @ViewBuilder private var warning: some View {
        Text("Project changed since export").fontWeight(.medium).fixedSize()
        Button("Export again") { model.start() }.soft().disabled(!model.ready)
            .help("Export the current cut using the settings above")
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
