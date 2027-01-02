import Posting
import SwiftUI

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

extension Post {
    /// The platforms it is for, each once.
    var goesTo: String {
        let names = Platform.allCases.filter { f in parts.contains { $0.platform == f } }.map(\.name)
        return names.isEmpty ? "No platform yet" : names.joined(separator: ", ")
    }
}

extension Part {
    /// For a post that was sent without a word on who sees it: nobody knows from here.
    var sentAudience: String? { platform == .youtube && privacy == nil && publishAt == nil && state != .draft ? "Audience not known" : nil }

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
