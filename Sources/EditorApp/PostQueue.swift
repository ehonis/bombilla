import Posting
import SwiftUI

/// Who can see a YouTube video, now or from a set time on.
struct WhoSees: View {
    let part: Part
    /// Both at once: kept one after the other, a video for one person could be public in between.
    let show: (Privacy?, Date?) -> Void
    private enum Choice: Hashable { case now(Privacy?), later }

    var body: some View {
        let unset = part.privacy == nil && part.publishAt == nil ? [Choice.now(nil)] : []
        ShareChoice("Who can see it", Binding<Choice> { part.publishAt == nil ? .now(part.privacy) : .later } set: { c in
            switch c {
            case .now(let p): show(p, nil)
            // The next full hour that leaves time to upload.
            case .later: show(.public, Date(timeIntervalSince1970: ((Date().timeIntervalSince1970 + 3600) / 3600).rounded(.up) * 3600))
            }
        }, unset + part.platform.privacies.map { Choice.now($0) } + [.later]) {
            switch $0 {
            case .now(let p): p?.words ?? "Choose an audience"
            case .later: "Public at a set time"
            }
        }
    }
}

struct GoesPublic: View {
    let part: Part
    let show: (Privacy?, Date?) -> Void

    var body: some View {
        // In whole minutes, as it is shown.
        DatePicker("Goes public", selection: Binding { part.publishAt ?? Date() } set: { show(.public, Date(timeIntervalSince1970: ($0.timeIntervalSince1970 / 60).rounded(.down) * 60)) }, in: Date()..., displayedComponents: [.date, .hourAndMinute])
            .labelsHidden().fixedSize()
    }
}

/// Posts that wait to be looked over together, and those on their way.
struct QueueView: View {
    var model: PostModel
    let export: ExportModel

    var body: some View {
        let queue = model.queue, ready = model.sendable.count, moving = model.moving
        VStack(spacing: 0) {
            if queue.isEmpty, moving.isEmpty {
                ShareEmpty(export: export, symbol: "square.stack", heading: "No posts queued", line: "Add videos here or queue drafts from Post. You’ll review them together before they upload in order.") {
                    Button("Add videos…") { model.chooseMany() }.soft(.main)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if !moving.isEmpty { Moving(model: model, posts: moving) }
                        if !queue.isEmpty {
                            Text("Waiting for your review").quiet(11).padding(.top, moving.isEmpty ? 0 : 8)
                            ForEach(queue) { p in
                                QueueRow(model: model, export: export, post: p, hurdle: model.hurdle(p, in: queue), first: p.id == queue.first?.id, last: p.id == queue.last?.id)
                            }
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 8)
                    .frame(maxWidth: 688, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if !queue.isEmpty || !moving.isEmpty || model.problem != nil {
                HStack(spacing: 10) {
                    Button("Add videos…") { model.chooseMany() }.soft()
                    Spacer()
                    if model.problem == nil, let n = model.notice { Text(n).font(.system(size: 11)).foregroundStyle(Color(Theme.agent)).lineLimit(2) }
                    if let t = model.problem { ShareFailure(problem: t) }
                    else if ready < queue.count { Text("\(queue.count - ready) of \(queue.count) cannot go yet").quiet(11) }
                    if !queue.isEmpty { Button(model.asking ? "Checking…" : ready < 2 ? "Review and post…" : "Review and post \(ready)…") { model.askToSendQueue() }.soft(.main).disabled(ready == 0 || model.asking) }
                }
                .padding(12)
                .background(Color(Theme.pane))
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL).map(\.path)
            guard !files.isEmpty else { return false }
            Task { await model.queue(files) }
            return true
        }
    }
}

private struct QueueRow: View {
    var model: PostModel
    let export: ExportModel
    let post: Post, hurdle: String?, first: Bool, last: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let p = post.parts.first { Thumbnail(image: model.queuedPicture(p), tall: model.queued(p)?.isTall ?? false).frame(width: 80) }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 2) {
                    Text(post.title.isEmpty ? "No title" : post.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    if let by = post.by { Text("By \(by)").font(.system(size: 11)).foregroundStyle(Color(Theme.agent)).lineLimit(1).padding(.leading, 6) }
                    Spacer(minLength: 8)
                    icon("chevron.up", "Send it earlier") { model.move(post, -1) }.disabled(first)
                    icon("chevron.down", "Send it later") { model.move(post, 1) }.disabled(last)
                    Button("Edit") { model.open(post.id) }.soft()
                    icon("xmark", "Take it out of the queue. It stays a draft") { model.leaveQueue(post) }
                }
                ForEach(post.parts) { p in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(model.queued(p)?.kind(p.platform) ?? p.platform.name).fontWeight(.medium)
                            Text(model.account(p)?.label ?? "No account selected").quiet().fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 6)
                        if p.platform.privacies.isEmpty { Text(p.shortAudience).foregroundStyle(p.audienceColor) } else {
                            let show = { (who: Privacy?, at: Date?) in model.change(post) { $0.show(p.id, to: who, from: at) } }
                            WhoSees(part: p, show: show).labelsHidden().fixedSize()
                            if p.publishAt != nil { GoesPublic(part: p, show: show) }
                        }
                    }
                }
                if let h = hurdle {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        let calm = model.isCalm(post)
                        Image(systemName: calm ? "clock" : "exclamationmark.triangle.fill").foregroundStyle(Color(calm ? Theme.quiet : Theme.wrong))
                        Text(h).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.system(size: 11))
                }
                if !model.waits(post.id) {
                    let old = Array(Set(post.parts.map(\.file))).sorted().filter { model.cuts.changed[$0] != nil }
                    ForEach(old, id: \.self) {
                        StaleLine(model: model, export: export, post: post.id, file: $0, title: old.count > 1 ? ($0 as NSString).lastPathComponent : nil)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(Theme.pane), in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
    }

    private func icon(_ name: String, _ help: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: name) }.soft(.bare).help(help).accessibilityLabel(help)
    }
}

/// What was sent today and is not all there.
private struct Moving: View {
    var model: PostModel
    let posts: [Post]

    var body: some View {
        let halted = model.halted.count
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Upload progress").quiet(11)
                Spacer()
                if halted > 0 { Button(halted == 1 ? "Resume 1" : "Resume all \(halted)") { model.goOnWithAll() }.soft() }
                if posts.contains(where: { $0.parts.contains { $0.state == .sending } }) { Button("Stop all") { model.stopAll() }.soft() }
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(posts) { post in
                    ForEach(post.parts) { p in
                        Button { model.open(post.id) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Image(systemName: p.isInLine ? "clock" : p.state.symbol).foregroundStyle(p.state.color).frame(width: 16)
                                Text(post.title(p)).lineLimit(1)
                                Text(p.platform.name).quiet(11)
                                Text(p.sentAudience ?? p.shortAudience).quiet(11)
                                Spacer(minLength: 8)
                                if let n = p.progress { ProgressView(value: n).frame(width: 110); Text("\(Int(n * 100))%").font(Font(Theme.digits(11))).foregroundStyle(Color(Theme.quiet)) }
                                else { Text(p.isInLine ? "Waiting for earlier uploads" : p.words).foregroundStyle(p.state.color) }
                                Image(systemName: "chevron.right").foregroundStyle(Color(Theme.quiet))
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(Theme.pane), in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
        }
    }
}

/// The last look at several posts: account, file, title, caption and who sees
/// it, for every upload. No shortcut here either: sending takes the person's click.
struct ConfirmAllView: View {
    var model: PostModel
    let sight: LastSight
    let export: ExportModel

    /// How many uploads there are of each kind of audience, those others see first.
    private var sums: [(text: String, color: Color)] {
        let parts = sight.rows.map(\.part)
        func n(_ t: String, _ c: NSColor, _ f: (Part) -> Bool) -> (String, Color)? { let n = parts.filter(f).count; return n == 0 ? nil : ("\(n) \(t)", Color(c)) }
        return [
            n("public at once", Theme.text) { $0.platform == .instagram || ($0.privacy == .public && $0.publishAt == nil) },
            n("public at a set time", Theme.text) { $0.publishAt != nil },
            n("for anyone with the link", Theme.text) { $0.privacy == .unlisted },
            n("only for you", Theme.soundLight) { $0.privacy == .private },
            n(parts.filter { $0.platform == .tiktok }.count == 1 ? "draft for TikTok" : "drafts for TikTok", Theme.soundLight) { $0.platform == .tiktok },
        ].compactMap(\.self)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Post these \(sight.posts.count)?").font(.system(size: 15, weight: .semibold))
                HStack(spacing: 12) { ForEach(sums, id: \.text) { Text($0.text).foregroundStyle($0.color) } }
            }
            ShareReview(sight: sight, model: model, export: export).frame(height: 400)
            HStack {
                Text("They go up one after the other. Keep Bombilla open until they are through.").quiet(11)
                Spacer()
                Button("Go back") { model.confirming = nil }.soft().keyboardShortcut(.cancelAction)
                Button("Post all \(sight.posts.count)") { model.send(sight.posts) }.soft(.main)
            }
        }
        .padding(20)
        .frame(width: 560)
        .background(OwnWindow { model.question = $0 })
        .background(Color(Theme.ground))
        .font(.system(size: 12))
        .foregroundStyle(Color(Theme.text))
    }
}

/// The same final review for a draft or a queue. All the words of the
/// snapshot, including the file and audience, scroll between the two markers.
struct ShareReview: View {
    let sight: LastSight
    var model: PostModel
    let export: ExportModel

    var body: some View {
        VStack(spacing: 10) {
            words
            StaleLines(model: model, sight: sight, export: export)
        }
    }

    private var words: some View {
        let queue = sight.posts.count > 1
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(sight.rows.enumerated()), id: \.offset) { _, row in
                    let p = row.part, caption = row.post.caption(p)
                    HStack(alignment: .top, spacing: 12) {
                        Thumbnail(image: row.picture, tall: row.file.isTall).frame(width: 80)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(row.post.title(p)).fontWeight(.semibold)
                            HStack(spacing: 6) {
                                Text(row.file.kind(p.platform)).fontWeight(.medium)
                                Text(row.account).lineLimit(queue ? 1 : nil)
                            }
                            Text(p.audience).foregroundStyle(p.audienceColor)
                                #if DEBUG
                                // Expose the laid-out label to the window self-test.
                                .textSelection(.enabled)
                                #endif
                            Text("\(row.file.name), \(row.file.facts)").quiet(11).lineLimit(queue ? 2 : nil).truncationMode(.middle)
                            if let l = LastLook.length(caption) { Text(l).font(.system(size: 11)).foregroundStyle(Color(Theme.text)) }
                            Text(caption.isEmpty ? "No caption" : LastLook.shown(caption)).foregroundStyle(Color(caption.isEmpty ? Theme.quiet : Theme.text)).textSelection(.enabled).padding(.top, 4)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(Theme.pane), in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
                }
            }
            .edges(of: sight.id, model)
        }
    }
}
