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
        VStack(alignment: .leading, spacing: 14) {
            Text("Post your film").font(Font(Theme.title))
            if !model.accounts.list.contains(where: { $0.state == .connected }) {
                Text("Connect YouTube, Instagram or TikTok to choose where your film goes. You’ll review the draft before posting.").quiet()
                Button("Connect an account…", action: showAccounts).soft(.main)
            } else {
                if export.hasProject {
                    Text("Export \(export.file.lastPathComponent) to \(export.folder.lastPathComponent) and start a draft. Nothing is posted.").quiet()
                    ShareSoundWarning(model: export)
                    HStack {
                        Button("Export and start draft") { export.startDraft() }.soft(.main).disabled(!export.ready)
                        Button("Export settings…") { model.goToExport() }.soft()
                    }
                    if export.progress != nil { Text("Another export is running.").quiet() }
                }
                Button("Choose a video…") { model.choose(newDraft: true) }.soft(export.hasProject ? .plain : .main)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 400, alignment: .leading)
        .padding(32)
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
        let action = passes == true ? "Check your connection and try again." : "Check the account and video before trying again."
        return ShareProblem("\(platform.name) couldn’t finish the upload. " + action, message ?? "")
    }
}
