import Posting
import SwiftUI

/// A large still only for the open draft. The queue keeps its small thumbnails.
struct SharePicture: View {
    let file: VideoFile
    @State private var picture: NSImage?

    var body: some View {
        Color(Theme.stage)
            .overlay {
                if let picture { Image(nsImage: picture).resizable().scaledToFit() }
            }
            .task { picture = await PostModel.picture(file, size: 1440) }
    }
}

struct ShareStart: View {
    var model: PostModel
    var export: ExportModel
    let showAccounts: () -> Void

    var body: some View {
        ScrollView { content.frame(maxWidth: .infinity, alignment: .leading) }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Post your film").font(Font(Theme.title))
            if !model.accounts.list.contains(where: { $0.state == .connected }) {
                Text("Connect YouTube, Instagram or TikTok to choose where your film goes. You’ll review the draft before posting.").quiet()
                Button("Connect an account…", action: showAccounts).soft(.main)
            } else {
                if export.hasProject && !export.hasCut {
                    Text("There’s nothing in the cut to export yet.").quiet()
                    Button("Add a clip in Edit") { export.edit() }.soft()
                } else if export.hasCut {
                    if let tile = export.tile {
                        Text("\(tile.title) · \(tile.facts) · \(tile.more)").fontWeight(.medium)
                        if export.needsName { Text("Give the film a name in Export settings.").quiet() }
                        else { Text("Export \(export.file.lastPathComponent) to \(export.folder.lastPathComponent) and start a draft. Nothing is posted.").quiet() }
                    } else { Text("Choose a preset in Export settings.").quiet() }
                    ShareFootageWarning(model: export)
                    ShareSoundWarning(model: export)
                    HStack {
                        Button("Export and start draft") { export.startDraft() }.soft(.main).disabled(!export.ready)
                        Button("Export settings…") { model.goToExport() }.soft()
                    }
                    if export.progress != nil { Text("Another export is running.").quiet() }
                }
                Button("Choose a video…") { model.choose(newDraft: true) }.soft(export.hasCut ? .plain : .main)
                if !model.showsList { Button("Start a draft without a video") { model.new() }.soft(.bare) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 400, alignment: .leading)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// A short reminder above the scroll view. Each full account, audience and
/// file is also written out in the draft between the reading markers.
struct ShareDestinations: View {
    var model: PostModel
    let showAccounts: () -> Void

    var body: some View {
        let parts = model.draft?.parts ?? []
        VStack(alignment: .leading, spacing: 5) {
            if parts.isEmpty {
                HStack {
                    Text("Choose a destination below or connect another account.").quiet()
                    Button("Accounts…", action: showAccounts).soft()
                }
            } else {
                ForEach(parts.prefix(3)) { p in
                    HStack(spacing: 10) {
                        Text(p.platform.name).fontWeight(.semibold).frame(width: 68, alignment: .leading)
                        Text(model.account(p)?.handle ?? model.account(p)?.name ?? "No account selected").lineLimit(1)
                        Spacer(minLength: 4)
                        Text(p.shortAudience).foregroundStyle(p.audienceColor).fixedSize()
                    }
                }
                if parts.count > 3 { Text("And \(parts.count - 3) more below").quiet(11) }
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 10)
        .frame(maxWidth: 688, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(Theme.pane))
    }
}

extension Part {
    var shortAudience: String {
        switch platform {
        case .instagram: "Public at once"
        case .tiktok: "Draft in your inbox"
        case .youtube:
            if let publishAt { "Public \(publishAt.formatted(date: .abbreviated, time: .shortened))" }
            else { privacy?.words ?? "Choose an audience" }
        }
    }

    var failure: ShareProblem {
        if state == .unsure {
            return ShareProblem("It may already be on \(platform.name). Check before sending again.", message ?? "")
        }
        // Saved parts retain the platform’s explanation. Several unrelated
        // failures allow a retry, including a full quota and an expired sign-in.
        guard let message, !message.isEmpty else { return ShareProblem("The upload to \(platform.name) failed.", "") }
        return ShareProblem(ShareProblem.postingReason(message), "")
    }
}

/// A live ruler in the same scroll view as both reading markers.
final class ReadingPage: NSView {
    var page = ""
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct ReadingMarker: NSViewRepresentable {
    let page: String
    let model: PostModel

    func makeNSView(context: Context) -> ReadingPage {
        let view = ReadingPage()
        view.page = page
        model.pages.add(view)
        return view
    }
    func updateNSView(_ view: ReadingPage, context: Context) { view.page = page }
}
