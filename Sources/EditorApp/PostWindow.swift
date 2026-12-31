import AVFoundation
import EditorCore
import EditorKit
import Posting
import SwiftUI
import UniformTypeIdentifiers

/// What the last sheet shows. Nothing that changes under it changes the sheet.
struct LastSight: Identifiable {
    struct Row { var part: Part, account: String, file: VideoFile, picture: NSImage? }
    let post: Post, rows: [Row]
    var id: String { post.id }
}

/// What the Post window shows and does.
@MainActor @Observable
final class PostModel {
    @ObservationIgnored let poster: Poster
    let accounts: AccountsModel
    /// Asks how to export the open project; the export it returns gives the finished file.
    @ObservationIgnored var export: () -> (@MainActor () async -> String?)? = { nil }

    private(set) var posts: [Post] = []
    /// The draft being written, which may not be on disk yet; nil while a sent post is shown.
    var draft: Post? { didSet { if draft != oldValue { save() } } }
    private(set) var shown: String?
    /// Videos to choose from in this draft, in the order they were added.
    private(set) var files: [VideoFile] = []
    private(set) var pictures: [String: NSImage] = [:]
    /// An agent changed the draft that is open.
    private(set) var notice: String?
    /// Parts whose video the person chose by hand.
    @ObservationIgnored private var picked: Set<String> = []
    private(set) var asking = false
    private(set) var trouble: String?
    private(set) var exporting = false
    /// Exactly what the person is asked to confirm, and what then goes out.
    var confirming: LastSight?

    private var saved: Post?
    private var saving: Task<Void, Never>?
    private var stamp: Date?
    private var book: PostBook { poster.book }

    init(_ poster: Poster, accounts: AccountsModel) {
        (self.poster, self.accounts) = (poster, accounts)
        reload()
    }

    var sent: Post? { draft == nil ? posts.first { $0.id == shown } : nil }

    /// Looks for changes while the window is open: an agent's, or how far a post got.
    func watch() async {
        while !Task.isCancelled {
            if book.stamp != stamp { reload(); accounts.reload() }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
    }

    private func reload() {
        stamp = book.stamp
        posts = book.all()
        guard let id = draft?.id, saving == nil, let there = posts.first(where: { $0.id == id }), there != saved else { return }
        if there.isDraft { notice = "\(there.by ?? "an agent") changed this draft. Look at it again.".capitalizedFirst; show(there) } else { draft = nil }
    }

    // MARK: choosing

    func new(_ paths: [String] = []) {
        flush()
        var p = Post()
        p.parts = Platform.allCases.filter(\.canPost).compactMap { f in accounts.list.first { $0.platform == f && $0.state == .connected }.map { Part(platform: f, account: $0.id, file: "") } }
        (saved, files, notice, trouble) = (p, [], nil, nil)
        (draft, shown) = (p, p.id)
        if !paths.isEmpty { Task { await add(paths) } }
    }

    func open(_ id: String) {
        // What saving had to say is about this draft, so it stays only with it.
        if draft?.id != id { flush(); (notice, trouble) = (nil, nil) } else { flush() }
        guard let p = try? book.post(id) else { return }
        show(p)
    }

    private func show(_ p: Post) {
        shown = p.id
        guard p.isDraft else { draft = nil; return }
        (saved, draft, files) = (p, p, [])
        Task { await add(p.parts.map(\.file).filter { !$0.isEmpty }, choose: false) }
    }

    /// A new draft with everything of a post that was sent.
    func again(_ p: Post) {
        flush()
        var d = Post(title: p.title, caption: p.caption)
        d.parts = p.parts.map { Part(platform: $0.platform, account: $0.account, file: $0.file, caption: $0.caption, privacy: $0.privacy) }
        saved = nil
        (draft, shown, files) = (d, d.id, [])
        Task { await add(d.parts.map(\.file), choose: false) }
    }

    func discard() {
        saving?.cancel()
        saving = nil
        if let d = draft { try? book.discard(d.id) }
        (draft, saved, shown, files) = (nil, nil, nil, [])
        reload()
    }

    // MARK: the draft

    private func save() {
        guard let d = draft, d != saved else { return }
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            if !Task.isCancelled { flush() }
        }
    }

    func flush() {
        saving?.cancel()
        saving = nil
        guard let d = draft, d != saved else { return }
        do {
            if let other = try book.save(draft: d, over: saved) { notice = "\(other.by ?? "an agent") changed this draft while you were in it. Yours was kept.".capitalizedFirst }
            (saved, trouble) = (d, nil)
        } catch { trouble = "\(error)".capitalizedFirst }
        reload()
    }

    /// Reads videos and gives each platform the one of its shape.
    func add(_ paths: [String], choose: Bool = true) async {
        let id = draft?.id
        for path in paths {
            do {
                let f = try await VideoFile.read(path)
                guard draft?.id == id else { return }
                if let i = files.firstIndex(where: { $0.path == f.path }) { files[i] = f } else { files.append(f) }
                if pictures[f.fingerprint + f.path] == nil { pictures[f.fingerprint + f.path] = await Self.picture(f) }
            } catch { trouble = "\(error)".capitalizedFirst }
        }
        guard draft?.id == id, var d = draft else { return }
        for i in d.parts.indices {
            if (choose && !picked.contains(d.parts[i].id)) || d.parts[i].file.isEmpty { d.parts[i].file = d.parts[i].platform.pick(files)?.path ?? "" }
            // The person is looking at the file as it is now.
            d.parts[i].fingerprint = file(d.parts[i])?.fingerprint
        }
        if d.title.isEmpty, let f = files.first { d.title = (f.name as NSString).deletingPathExtension }
        draft = d
    }

    func pick(_ path: String, for part: String) {
        guard var d = draft, let i = d.parts.firstIndex(where: { $0.id == part }) else { return }
        picked.insert(part)
        (d.parts[i].file, d.parts[i].fingerprint) = (path, files.first { $0.path == path }?.fingerprint)
        draft = d
    }

    func remove(_ f: VideoFile) {
        files.removeAll { $0.path == f.path }
        guard var d = draft else { return }
        for i in d.parts.indices where d.parts[i].file == f.path {
            let other = d.parts[i].platform.pick(files)
            (d.parts[i].file, d.parts[i].fingerprint) = (other?.path ?? "", other?.fingerprint)
        }
        draft = d
    }

    func choose() {
        let panel = NSOpenPanel()
        (panel.allowsMultipleSelection, panel.allowedContentTypes) = (true, [.mpeg4Movie, .quickTimeMovie, .movie])
        panel.message = "Choose the finished video. Add a vertical and a horizontal version to give each platform its own"
        guard panel.runModal() == .OK else { return }
        Task { await add(panel.urls.map(\.path)) }
    }

    func exportFirst() {
        guard let export = export() else { return }
        exporting = true
        let id = draft?.id
        Task {
            if let path = await export() {
                // It belongs to the draft it was made for, open or not by now.
                if draft?.id == id { await add([path]) } else { trouble = "The export for the other draft is finished: \((path as NSString).lastPathComponent)" }
            }
            exporting = false
        }
    }

    func add(_ p: Platform, _ a: Account?) {
        let f = p.pick(files)
        var part = Part(platform: p, account: a?.id, file: f?.path ?? "")
        part.fingerprint = f?.fingerprint
        draft?.parts.append(part)
    }

    /// Accounts the draft does not go to yet; a platform without one is there once.
    var more: [(platform: Platform, account: Account?)] {
        Platform.allCases.filter(\.canPost).flatMap { p -> [(platform: Platform, account: Account?)] in
            let used = draft?.parts.filter { $0.platform == p } ?? [], there = accounts.list.filter { $0.platform == p }
            if there.isEmpty { return used.isEmpty ? [(p, nil)] : [] }
            return there.filter { a in !used.contains { $0.account == a.id } }.map { (p, $0) }
        }
    }

    func file(_ p: Part) -> VideoFile? { files.first { $0.path == p.file } }
    func picture(_ p: Part) -> NSImage? { file(p).flatMap { pictures[$0.fingerprint + $0.path] } }
    func account(_ p: Part) -> Account? { accounts.list.first { $0.id == p.account } }

    func checks(_ p: Part) -> [Check] {
        guard let d = draft else { return [] }
        if p.file.isEmpty { return [Check(stops: true, text: "Choose a video")] }
        return p.platform.checks(p, of: d, file: file(p), account: account(p))
    }

    /// The first thing in the way. Its card can be out of sight, so it is said beside the button too.
    var hurdle: String? {
        guard let d = draft, !d.parts.isEmpty else { return "Choose where it goes" }
        if d.parts.allSatisfy(\.file.isEmpty) { return "Choose a video" }
        return d.parts.compactMap { p in self.checks(p).first(where: \.stops).map { "\(p.platform.name): \($0.text)" } }.first
    }
    var ready: Bool { hurdle == nil }

    // MARK: sending

    /// Asks the platforms who the accounts are and reads every file once more, then shows what would go out.
    func askToSend() {
        guard !asking, let id = draft?.id else { return }
        asking = true
        flush()
        Task {
            defer { asking = false }
            await accounts.accounts.check()
            accounts.reload()
            guard draft?.id == id else { return }
            await add(draft?.parts.map(\.file) ?? [], choose: false)
            if ready, let d = draft {
                confirming = LastSight(post: d, rows: d.parts.compactMap { p in file(p).map { .init(part: p, account: account(p)?.label ?? "?", file: $0, picture: picture(p)) } })
            }
        }
    }

    /// The click. Sends what stood on the sheet, whatever the draft says by now.
    func send(_ seen: Post) {
        confirming = nil
        saving?.cancel()
        saving = nil
        Task {
            do {
                try await poster.send(seen)
                if draft == nil || draft?.id == seen.id { (draft, saved, shown) = (nil, nil, seen.id) }
            } catch { trouble = "\(error)".capitalizedFirst }
            reload()
        }
    }

    func retry(_ post: Post, _ part: Part, isNotThere: Bool = false) {
        Task {
            do { try await poster.retry(post.id, part.id, isNotThere: isNotThere) } catch { trouble = "\(error)".capitalizedFirst }
            reload()
        }
    }

    func check(_ post: Post, _ part: Part) {
        Task {
            do { try await poster.check(post.id, part.id) } catch { trouble = "\(error)".capitalizedFirst }
            reload()
        }
    }

    func stop(_ part: Part) { Task { await poster.stop(part.id) } }
    func refresh() { Task { await poster.refresh() } }

    private static func picture(_ f: VideoFile) async -> NSImage? {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: f.path)))
        (g.appliesPreferredTrackTransform, g.maximumSize) = (true, CGSize(width: 240, height: 240))
        guard let (image, _) = try? await g.image(at: CMTime(seconds: min(1, f.seconds / 2), preferredTimescale: 600)) else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }
}

/// File › Post: drafts, what was sent, and the one button that sends.
struct PostView: View {
    @Bindable var model: PostModel
    let showAccounts: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            PostList(model: model).frame(width: 210)
            Group {
                if model.draft != nil { DraftView(model: model, showAccounts: showAccounts).id(model.shown) }
                else if let p = model.sent { SentView(model: model, post: p).id(p.id) }
                else { Text("Make a new post, or choose one on the left.").quiet().frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(Theme.ground))
        .font(.system(size: 12))
        .foregroundStyle(Color(Theme.text))
        .task { await model.watch() }
        .sheet(item: $model.confirming) { ConfirmView(model: model, sight: $0) }
    }
}

private struct PostList: View {
    var model: PostModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { model.new() } label: { Label("New post", systemImage: "plus").frame(maxWidth: .infinity) }.soft()
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    section("Drafts", model.posts.filter(\.isDraft))
                    section("Sent", model.posts.filter { !$0.isDraft })
                }
            }
        }
        .padding(12)
        .frame(maxHeight: .infinity)
        .background(Color(Theme.pane))
    }

    @ViewBuilder private func section(_ name: String, _ posts: [Post]) -> some View {
        if !posts.isEmpty {
            Text(name).quiet(11).padding(.horizontal, 8).padding(.top, 8)
            ForEach(posts) { p in
                Button { model.open(p.id) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(p.title.isEmpty ? "No title" : p.title).lineLimit(1)
                        HStack(spacing: 4) {
                            if let s = p.worst { Image(systemName: s.symbol).foregroundStyle(s.color) }
                            Text(p.isDraft && p.by != nil ? "By \(p.by!)" : p.created.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(Color(p.isDraft && p.by != nil ? Theme.agent : Theme.quiet)).lineLimit(1)
                        }
                        .font(.system(size: 11))
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(Theme.control).opacity(model.shown == p.id ? 1 : 0), in: .rect(cornerRadius: Theme.controlRadius, style: .continuous))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: a draft

private struct DraftView: View {
    @Bindable var model: PostModel
    let showAccounts: () -> Void
    @State private var discarding = false

    private var draft: Binding<Post> { Binding { model.draft ?? Post() } set: { if model.draft != nil { model.draft = $0 } } }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let n = model.notice { Text(n).foregroundStyle(Color(Theme.agent)) }
                    if let n = model.draft?.note {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("From \(model.draft?.by ?? "an agent")").font(.system(size: 11)).foregroundStyle(Color(Theme.agent))
                            Text(n).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    videos
                    field("Title") { TextField("Name of the video, and its title on YouTube", text: draft.title).softInput() }
                    field("Caption") { CaptionField(text: draft.caption) }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Where it goes").quiet(11)
                        ForEach(draft.parts) { PartCard(model: model, part: $0, showAccounts: showAccounts) }
                        if !model.more.isEmpty {
                            HStack(spacing: 6) {
                                ForEach(Array(model.more.enumerated()), id: \.offset) { _, m in
                                    Button { model.add(m.platform, m.account) } label: { Label([m.platform.name, m.account?.handle ?? m.account?.name].compactMap(\.self).joined(separator: " "), systemImage: "plus") }.soft()
                                }
                            }
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            HStack(spacing: 10) {
                Button("Discard") { discarding = true }.soft(.bare)
                Spacer()
                if let t = model.trouble { Text(t).foregroundStyle(Color(Theme.wrong)).lineLimit(2) } else if let h = model.hurdle { Text(h).quiet(11).lineLimit(2).multilineTextAlignment(.trailing) }
                Button(model.asking ? "Checking…" : "Look over and post…") { model.askToSend() }.soft(.main).disabled(!model.ready || model.asking)
            }
            .padding(12)
            .background(Color(Theme.pane))
        }
        .confirmationDialog("Discard this draft?", isPresented: $discarding) { Button("Discard", role: .destructive) { model.discard() } }
    }

    private var videos: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Video").quiet(11)
            HStack(alignment: .top, spacing: 10) {
                ForEach(model.files, id: \.path) { f in
                    HStack(spacing: 10) {
                        Thumbnail(image: model.pictures[f.fingerprint + f.path], tall: f.isTall)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(f.name).lineLimit(1).truncationMode(.middle)
                            Text(f.facts).quiet(11).fixedSize(horizontal: false, vertical: true)
                            Button("Remove") { model.remove(f) }.buttonStyle(.plain).quiet(11)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: 260, alignment: .leading)
                    .background(Color(Theme.pane), in: .rect(cornerRadius: Theme.paneRadius, style: .continuous))
                }
            }
            HStack(spacing: 8) {
                Button(model.files.isEmpty ? "Choose a video…" : "Add another version…") { model.choose() }.soft(model.files.isEmpty ? .main : .plain)
                Button(model.exporting ? "Exporting…" : "Export the open project…") { model.exportFirst() }.soft().disabled(model.exporting)
            }
        }
    }

    private func field(_ name: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) { Text(name).quiet(11); content() }
    }
}

private struct PartCard: View {
    var model: PostModel
    @Binding var part: Part
    let showAccounts: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(part.platform.name).font(.system(size: 13, weight: .semibold))
                Spacer()
                Button { model.draft?.parts.removeAll { $0.id == part.id } } label: { Image(systemName: "xmark") }.soft(.bare).help("Do not post to \(part.platform.name)").accessibilityLabel("Do not post to \(part.platform.name)")
            }
            HStack(spacing: 8) {
                let there = model.accounts.list.filter { $0.platform == part.platform }
                if there.isEmpty { Button("Connect an account…", action: showAccounts).soft() } else {
                    Picker("Account", selection: $part.account) {
                        ForEach(there) { Text($0.label).tag(String?.some($0.id)) }
                        if model.account(part) == nil { Text("Choose an account").tag(part.account) }
                    }
                }
                if !model.files.isEmpty {
                    Picker("Video", selection: Binding { part.file } set: { model.pick($0, for: part.id) }) {
                        ForEach(model.files, id: \.path) { Text($0.name).tag($0.path) }
                        if model.file(part) == nil { Text(part.file.isEmpty ? "Choose a video" : (part.file as NSString).lastPathComponent).tag(part.file) }
                    }
                }
                if !part.platform.privacies.isEmpty {
                    Picker("Who can see it", selection: $part.privacy) { ForEach(part.platform.privacies, id: \.self) { Text($0.words).tag(Privacy?.some($0)) } }
                }
                Spacer(minLength: 0)
            }
            .labelsHidden()
            .fixedSize(horizontal: false, vertical: true)
            if part.caption != nil {
                CaptionField(text: Binding { part.caption ?? "" } set: { part.caption = $0 })
                Button("Use the shared caption") { part.caption = nil }.buttonStyle(.plain).quiet(11)
            } else {
                Button("Its own caption") { part.caption = model.draft?.caption ?? "" }.buttonStyle(.plain).quiet(11)
            }
            Checks(list: model.checks(part))
        }
        .padding(14)
        .background(Color(Theme.pane), in: .rect(cornerRadius: Theme.paneRadius, style: .continuous))
    }
}

private struct Checks: View {
    let list: [Check]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(list.enumerated()), id: \.offset) { _, c in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: c.stops ? "exclamationmark.triangle.fill" : "info.circle").foregroundStyle(Color(c.stops ? Theme.wrong : Theme.quiet))
                    Text(c.text).foregroundStyle(Color(c.stops ? Theme.text : Theme.quiet)).fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 11))
            }
        }
    }
}

private struct CaptionField: View {
    @Binding var text: String
    var body: some View { TextField("What to say with it", text: $text, axis: .vertical).lineLimit(3...10).softInput() }
}

private struct Thumbnail: View {
    let image: NSImage?
    let tall: Bool
    var body: some View {
        ZStack {
            Color(Theme.stage)
            if let image { Image(nsImage: image).resizable().scaledToFill() }
        }
        .frame(width: tall ? 45 : 80, height: tall ? 80 : 45)
        .clipShape(.rect(cornerRadius: 6, style: .continuous))
        .accessibilityHidden(true)
    }
}

// MARK: the last look

/// Account, file, caption and privacy of everything that would go out. Its
/// button has no shortcut: sending takes the person's click.
private struct ConfirmView: View {
    var model: PostModel
    let sight: LastSight
    private var post: Post { sight.post }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(post.parts.count == 1 ? "Post this?" : "Post these \(post.parts.count)?").font(.system(size: 15, weight: .semibold))
            // Where it goes and who sees it stays in sight, however long a caption is.
            VStack(alignment: .leading, spacing: 10) {
                ForEach(sight.rows, id: \.part.id) { row in
                    let p = row.part
                    HStack(alignment: .top, spacing: 12) {
                        // One column for the words, whatever the shapes.
                        Thumbnail(image: row.picture, tall: row.file.isTall).frame(width: sight.rows.contains { !$0.file.isTall } ? 80 : 45)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(p.platform.name).fontWeight(.semibold)
                                Text(row.account).lineLimit(1)
                            }
                            Text(p.audience).foregroundStyle(Color(p.privacy == .private || p.platform == .tiktok ? Theme.soundLight : Theme.you))
                            Text("\(row.file.name), \(row.file.facts)").quiet(11).lineLimit(2).truncationMode(.middle)
                            if let l = LastLook.length(post.caption(p)) { Text(l).font(.system(size: 11)).foregroundStyle(Color(Theme.you)) }
                        }
                    }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(sight.rows, id: \.part.id) { row in
                        let p = row.part
                        VStack(alignment: .leading, spacing: 4) {
                            Text("On \(p.platform.name), \(row.account)").quiet(11)
                            if p.platform == .youtube { Text(post.title).fontWeight(.medium) }
                            Text(post.caption(p).isEmpty ? "No caption" : LastLook.shown(post.caption(p))).foregroundStyle(Color(post.caption(p).isEmpty ? Theme.quiet : Theme.text)).textSelection(.enabled)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 220)
            .background(Color(Theme.pane), in: .rect(cornerRadius: Theme.paneRadius, style: .continuous))
            HStack {
                Spacer()
                Button("Go back") { model.confirming = nil }.soft().keyboardShortcut(.cancelAction)
                Button(post.parts.allSatisfy { $0.platform == .tiktok } ? "Send the draft" : "Post") { model.send(post) }.soft(.main)
            }
        }
        .padding(20)
        .frame(width: 480)
        .background(Color(Theme.ground))
        .font(.system(size: 12))
        .foregroundStyle(Color(Theme.text))
    }
}

// MARK: what became of it

private struct SentView: View {
    var model: PostModel
    let post: Post

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(post.title.isEmpty ? "No title" : post.title).font(.system(size: 17, weight: .semibold))
                        Text((post.parts.compactMap(\.sent).min() ?? post.created).formatted(date: .long, time: .shortened)).quiet(11)
                    }
                    Spacer()
                    Button("Use for a new post") { model.again(post) }.soft(.bare)
                }
                if let t = model.trouble { Text(t).foregroundStyle(Color(Theme.wrong)) }
                ForEach(post.parts) { SentPart(model: model, post: post, part: $0) }
            }
            .padding(20)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onAppear { model.refresh() }
    }
}

private struct SentPart: View {
    var model: PostModel
    let post: Post
    let part: Part
    @State private var copied = false
    @State private var asking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: part.state.symbol).foregroundStyle(part.state.color)
                Text(part.platform.name).font(.system(size: 13, weight: .semibold))
                Text(part.accountName ?? "").quiet()
                Spacer()
                Text(part.state.words(part.platform)).foregroundStyle(part.state.color)
            }
            if part.state == .sending {
                HStack(spacing: 10) {
                    ProgressView(value: part.progress ?? 0)
                    Text("\(Int((part.progress ?? 0) * 100))%").font(Font(Theme.digits(11))).foregroundStyle(Color(Theme.quiet))
                    Button("Stop") { model.stop(part) }.soft()
                }
            }
            if let m = part.message { Text(m.capitalizedFirst).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            Text("\((part.file as NSString).lastPathComponent), \(part.audience.lowercasedFirst)").quiet(11)
            if !post.caption(part).isEmpty { Text(post.caption(part)).quiet(11).lineLimit(3).textSelection(.enabled) }
            HStack(spacing: 8) {
                if let l = part.link, let u = URL(string: l) {
                    Button("Open") { NSWorkspace.shared.open(u) }.soft()
                    Button(copied ? "Copied" : "Copy link") { copy(l) }.soft()
                }
                if part.platform == .tiktok, part.state == .waiting {
                    Button(copied ? "Copied" : "Copy caption") { copy(post.caption(part)) }.soft(.main)
                }
                if part.state == .processing || part.state == .waiting { Button("Check again") { model.refresh() }.soft() }
                switch part.state {
                case .failed: Button("Try again") { model.retry(post, part) }.soft(.main)
                case .stopped: Button("Go on") { model.retry(post, part) }.soft(.main)
                case .unsure:
                    Button("Check again") { model.check(post, part) }.soft(.main)
                    Button("It is not there, send it again…") { asking = true }.soft()
                default: EmptyView()
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(Theme.pane), in: .rect(cornerRadius: Theme.paneRadius, style: .continuous))
        .confirmationDialog("Did you look on \(part.platform.name)?", isPresented: $asking) {
            Button("It is not there. Send it again") { model.retry(post, part, isNotThere: true) }
        } message: { Text("If the video is there after all, this posts it a second time.") }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        copied = true
    }
}

// MARK: words

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}

private extension Privacy {
    var words: String {
        switch self {
        case .private: "Only you"
        case .unlisted: "Anyone with the link"
        case .public: "Everyone"
        }
    }
}

private extension Part {
    /// Who will see it, in a few words.
    var audience: String {
        switch platform {
        case .youtube: "Seen by \(privacy?.words.lowercasedFirst ?? "?") (\(privacy?.rawValue ?? "?"))"
        case .instagram: "Public at once, as a Reel"
        case .tiktok: "A draft for your TikTok inbox. You post it on your phone"
        }
    }
}

private extension Part.State {
    var symbol: String {
        switch self {
        case .draft: "pencil"
        case .sending: "arrow.up.circle"
        case .processing: "clock"
        case .waiting: "tray.full.fill"
        case .posted: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .unsure: "questionmark.circle.fill"
        case .stopped: "pause.circle"
        }
    }

    var color: Color {
        switch self {
        case .posted: Color(Theme.soundLight)
        case .failed: Color(Theme.wrong)
        case .waiting, .unsure: Color(Theme.you)
        default: Color(Theme.quiet)
        }
    }

    func words(_ p: Platform) -> String {
        switch self {
        case .draft: "Draft"
        case .sending: "Sending"
        case .processing: "\(p.name) is working on it"
        case .waiting: p == .tiktok ? "Waiting in your TikTok app" : "Waiting"
        case .posted: "Posted"
        case .failed: "Not posted"
        case .unsure: "Not known"
        case .stopped: "Stopped"
        }
    }
}

private extension Post {
    /// The state that most needs a look.
    var worst: Part.State? {
        isDraft ? nil : [Part.State.failed, .unsure, .stopped, .sending, .processing, .waiting, .posted].first { s in parts.contains { $0.state == s } }
    }
}

private extension VideoFile {
    var facts: String { "\(width)×\(height), \(Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))), \(bytes.formatted(.byteCount(style: .file)))" }
}
