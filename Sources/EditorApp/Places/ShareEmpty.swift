import EditorCore
import EditorKit
import MediaEngine
import SwiftUI

/// Post, Queue and Sent with nothing in them: the film, what comes here, and how to begin.
struct ShareEmpty<Buttons: View>: View {
    let export: ExportModel
    let symbol: String, heading: String, line: String
    @ViewBuilder let buttons: () -> Buttons

    var body: some View {
        GeometryReader { g in
            let narrow = g.size.width < 560
            ScrollView {
                let all = narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 20)) : AnyLayout(HStackLayout(alignment: .center, spacing: 32))
                all {
                    picture(narrow)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(heading).font(Font(Theme.heading))
                        Text(line).quiet().fixedSize(horizontal: false, vertical: true)
                        VStack(alignment: .leading, spacing: 8) { buttons() }.padding(.top, 8)
                    }
                    .frame(maxWidth: 340, alignment: .leading)
                }
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: g.size.height)
            }
        }
        .task(id: export.frameKey) { await export.loadFrame() }
    }

    private func picture(_ narrow: Bool) -> some View {
        let shape = export.frame?.size ?? CGSize(width: 9, height: 16), most: CGFloat = narrow ? 180 : 300
        let k = min(most / max(1, shape.height), (narrow ? 240 : 320) / max(1, shape.width))
        return RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Color(Theme.pane))
            .overlay {
                if let f = export.frame { Image(nsImage: f).resizable().scaledToFill() }
                else { Image(systemName: symbol).font(.system(size: 28)).foregroundStyle(Color(Theme.quiet)) }
            }
            .frame(width: shape.width * k, height: shape.height * k)
            .clipShape(.rect(cornerRadius: Theme.cardRadius, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Post with no draft open.
struct ShareStart: View {
    var model: PostModel
    var export: ExportModel
    let showAccounts: () -> Void

    private var connected: Bool { model.accounts.list.contains { $0.state == .connected } }

    var body: some View {
        ShareEmpty(export: export, symbol: "paperplane", heading: "Post your film",
                   line: connected ? ready : "Connecting needs a free developer app from each platform, set up once. Until then you can write a draft, or send the film yourself.") {
            if connected {
                if export.hasProject && !export.hasCut { Button("Add a clip in Edit") { export.edit() }.soft(.main) }
                if export.hasCut {
                    ShareFootageWarning(model: export)
                    ShareSoundWarning(model: export)
                    HStack(spacing: 8) {
                        Button("Export and start draft") { export.startDraft() }.soft(.main).disabled(!export.ready)
                        Button("Export settings…") { model.goToExport() }.soft()
                    }
                    if export.progress != nil { Text("Another export is running.").quiet() }
                }
                HStack(spacing: 8) {
                    Button("Choose a video…") { model.choose(newDraft: true) }.soft(export.hasProject ? .plain : .main)
                    if !model.showsList { Button("Start a draft") { model.new() }.soft() }
                }
            } else {
                Button("Connect an account…", action: showAccounts).soft(.main)
                Button("Start a draft") { model.new() }.soft()
            }
            SendFilm(export: export)
        }
    }

    private var ready: String {
        if export.hasProject, !export.hasCut { return "There’s nothing in the cut to export yet." }
        guard export.hasCut else { return "Choose a finished video, or write the draft first. Nothing is posted until you review it." }
        guard let tile = export.tile else { return "Choose a preset in Export settings." }
        if export.needsName { return "Give the film a name in Export settings." }
        return "Exports \(export.file.lastPathComponent) to \(export.folder.lastPathComponent) as \(tile.title), \(tile.facts), and starts a draft with it. Nothing is posted."
    }
}

/// The finished film by AirDrop, Messages or whatever this Mac shares with. The person picks.
struct SendFilm: View {
    var export: ExportModel

    var body: some View {
        if let film = export.current {
            AnchorButton(title: "Send the film to your phone…") { v in if export.available(film.path) { FinishedFile.share(URL(fileURLWithPath: film.path), from: v) } }
                .help("Shares \((film.path as NSString).lastPathComponent)")
        } else if export.hasCut {
            Button("Send the film to your phone…") { export.toSend() }.soft()
                .help("Export the film first, then share the file")
        }
    }
}
