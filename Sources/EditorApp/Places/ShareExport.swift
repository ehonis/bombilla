import EditorCore
import EditorKit
import MediaEngine
import SwiftUI

struct ShareExport: Identifiable, Equatable {
    let record: ExportRecord
    /// The cut it was made from is another one by now.
    var changed = false
    /// The file is not where it was written, or another one took its place.
    var gone = false

    var id: String { record.id }
    var path: String { record.path }
    var file: ShownFile { ShownFile(path: record.path, mark: record.fingerprint) }
    var date: Date { record.date }

    /// When, with which preset, and of which version.
    var facts: String {
        [date.inARow, record.preset.map(ExportModel.Tile.title), record.versionName.map { "Version \($0)" }].compactMap { $0 }.joined(separator: " · ")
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
    @State private var holder = GripHolder()
    @State private var checking = false
    @State private var answer: String?
    @State private var problem: ShareProblem?
    @State private var playing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Thumbnail(image: model.pictures[export.id], tall: (model.pictures[export.id]?.size).map { $0.height > $0.width } ?? true, small: true)
                VStack(alignment: .leading, spacing: 3) {
                    Text((export.path as NSString).lastPathComponent).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Text(export.facts).quiet(11).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .opacity(export.gone ? 0.5 : 1)
            .overlay {
                if !export.gone { FileGripView(file: export.file, holder: holder, picture: model.pictures[export.id], isThere: model.available, verify: verify) }
            }
            if export.gone {
                Text("The file is gone. It was moved, replaced or deleted.").fixedSize(horizontal: false, vertical: true)
            }
            if export.gone || export.changed {
                let why = model.whyNotAgain(export.record)
                ViewThatFits(in: .horizontal) {
                    HStack { warning(why) }
                    VStack(alignment: .leading, spacing: 6) { warning(why) }
                }
                if let why = why ?? model.refused[export.id] { Text(why).quiet(11).fixedSize(horizontal: false, vertical: true) }
            }
            if !export.gone {
                HStack(spacing: 6) {
                    Button("Play") { if model.available(export.file) { playing = true } }.soft()
                        .popover(isPresented: $playing, arrowEdge: .leading) {
                            FilmPopover(path: export.path, mark: export.record.fingerprint, shape: model.pictures[export.id]?.size ?? CGSize(width: 9, height: 16))
                        }
                    AnchorButton(title: "Share…") { v in if model.available(export.file) { FinishedFile.share(export.file.url, from: v) } }
                    AnchorButton(title: "More for this file", symbol: "ellipsis", look: .bare) { v in
                        holder.grip?.makeMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: v.isFlipped ? v.bounds.maxY + 4 : -4), in: v)
                    }
                    Spacer(minLength: 0)
                    if let draft = model.draft(holding: export) { Button("Go to draft") { model.toDraft(draft) }.soft() }
                    else { Button("Post this…") { model.post(export.file) }.soft() }
                }
            }
            if checking { Text("Checking…").quiet() }
            if let problem { ShareFailure(problem: problem) }
            if let answer { Text(answer).quiet().fixedSize(horizontal: false, vertical: true) }
        }
        .padding(10).background(Color(Theme.raised), in: .rect(cornerRadius: Theme.paneRadius))
    }

    @ViewBuilder private func warning(_ why: String?) -> some View {
        if export.changed, !export.gone { Text("The film changed after this export.").fixedSize() }
        if why == nil {
            Button("Export again") { model.again(export) }.soft().disabled(!model.canExportAgain)
                .help("Exports the cut as it is now with the same preset, as a new file beside this one")
        }
    }

    private func verify() {
        guard !checking else { return }
        (checking, answer, problem) = (true, nil, nil)
        Task {
            defer { checking = false }
            do { answer = try await model.verify(export.file) }
            catch { problem = ShareProblem("Can’t verify this video. Locate the file or export it again.", error) }
        }
    }
}

extension Date {
    /// A moment in a narrow row: the time today, the day and time this year, else the day.
    var inARow: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(self) { return formatted(date: .omitted, time: .shortened) }
        guard calendar.isDate(self, equalTo: Date(), toGranularity: .year) else { return formatted(date: .abbreviated, time: .omitted) }
        return formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }
}
