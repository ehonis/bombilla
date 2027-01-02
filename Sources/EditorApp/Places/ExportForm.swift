import AppKit
import EditorCore
import EditorKit
import MediaEngine
import SwiftUI

/// What Share › Export shows and does. The export itself is export.start, as for an agent.
@MainActor @Observable
final class ExportModel {
    struct Tile: Identifiable, Equatable {
        var title: String { Self.title(id) }
        static func title(_ id: String) -> String { id == "youtube" ? "YouTube" : id.capitalizedFirst }
        var purpose: String {
            switch id {
            case "reel": "Reels and Shorts"
            case "social": "Vertical feeds"
            case "story": "Stories and ads"
            case "lesson": "Course videos"
            case "youtube": "4K video"
            case "master": "Further editing"
            default: isMaster ? "For editing" : "For sharing"
            }
        }
        var id: String, facts: String, more: String, shape: CGFloat, container: String, isMaster: Bool, summary: String
    }
    enum End: Equatable { case done(String), stopped, failed(String) }

    @ObservationIgnored private unowned let owner: MainWindowController
    private(set) var tiles: [Tile] = []
    private(set) var hasProject = false
    private(set) var hasCut = false
    private(set) var renderDigest: String?
    private(set) var macs: [String] = []
    /// Originals that are not here, though their previews are.
    private(set) var missing = 0
    /// Files of which there is nothing here.
    private(set) var gone = 0
    /// Tracks that are left out because another one is soloed.
    private(set) var solo: String?
    private(set) var preset = ""
    var name = ""
    private(set) var folder: URL
    /// The other Mac that does it; nil: this one.
    var mac: String?
    var draft = false
    /// 0…1 while an export runs, whoever started it.
    private(set) var progress: Double? { didSet { DockProgress.show(progress) } }
    private(set) var says = ""
    /// Something is exported, or a draft still takes in what was.
    var isBusy: Bool { progress != nil || posting?.wait?.runs == true }
    /// What became of the last export of each project.
    private var ends: [String: End] = [:]
    /// Of the one that is open. What was made of another says nothing here.
    var end: End? { given.flatMap { ends[$0] } }
    /// The last ones of this project, whoever started them and whenever. Only the newest at a
    /// given path still describes the file that can be opened.
    private(set) var recent: [ShareExport] = []
    /// Of the recent exports, by their id.
    private(set) var pictures: [String: NSImage] = [:]
    @ObservationIgnored private let book: ExportBook
    @ObservationIgnored private var news: ExportNews?

    func loadRecent() async {
        guard let project = given else { return }
        let book = book
        // A file can be on a disk that takes its time.
        let latest = await Task.detached { book.recent(of: project) }.value
        let marks = await PatientReads.shared.each(Set(latest.map(\.path))) { (try? Editor.mark(URL(fileURLWithPath: $0))) ?? "" }
        guard project == given else { return }
        let was = Dictionary(recent.map { ($0.id, $0) }) { $1 }
        // Of one that is on a disk without an answer nothing new is said.
        let next = latest.map { r in
            ShareExport(record: r, changed: was[r.id]?.changed ?? false, gone: marks[r.path].map { !Editor.fits($0, r.fingerprint) } ?? was[r.id]?.gone ?? false)
        }
        if recent != next { recent = next }
        refreshDigest()
        for e in next where !e.gone && pictures[e.id] == nil {
            if let p = await FilmPicture.make(e.path, mark: e.record.fingerprint) { pictures[e.id] = p }
        }
    }

    private func refreshDigest() {
        guard !recent.isEmpty, owner.here == .share, let now = owner.project else { return }
        // Each is compared with the version it was made from. Most are of one, so that is worked out once.
        var digests: [EntityID?: String] = [:]
        func digest(_ p: Project) -> String? {
            if let d = digests[p.version] { return d }
            let d = try? p.renderDigest()
            digests[p.version] = d
            return d
        }
        let open = digest(now)
        let next = recent.map { e in
            var e = e
            e.changed = e.record.film(in: now).map { digest($0) != e.record.digest } ?? false
            return e
        }
        if renderDigest != open { renderDigest = open }
        if recent != next { recent = next }
    }

    /// The newest finished file that shows the cut as it is. One made from another version is no
    /// older for that, but it is another film.
    var current: ShareExport? { recent.first { !$0.gone && $0.record.digest == renderDigest } }

    func verify(_ file: ShownFile) async throws -> String {
        guard let project = given, recent.contains(where: { $0.file == file && $0.record.project == project }) else {
            throw EditorError(.conflict, "Choose an export of the open project.")
        }
        let facts = try await owner.call("export.verify", ["path": .string(file.path)])
        guard await file.isThere() == true else { throw EditorError(.conflict, "The file was replaced.") }
        guard project == given else { throw EditorError(.conflict, "The open project changed. Verify again.") }
        return try ShareExport.answer(facts)
    }

    func saveFrame() { if hasCut { owner.saveStill() } }
    func edit() { owner.go(to: .edit, tab: "Media") }
    func presets() { (NSApp.delegate as? AppDelegate)?.saveExportPreset(nil) }
    func settings() { (NSApp.delegate as? AppDelegate)?.showSettings(nil) }

    /// The project the form is filled in for.
    private var given: String?
    /// The person picked the preset for this project. Until then it follows the film's shape.
    @ObservationIgnored private var chosen = false

    init(_ owner: MainWindowController) {
        self.owner = owner
        let kept = owner.memory.exportFolder.map { URL(fileURLWithPath: $0) }.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        book = ExportBook(directory: owner.runtime.editor.settings.directory)
        folder = kept ?? FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser
        news = ExportNews(owner.runtime.jobs)
    }

    /// The film where the playhead is, for the pages with nothing in them.
    private(set) var frame: NSImage?
    var frameKey: String { "\(given ?? "") \(hasCut) \(revision)" }
    private var revision = 0
    func loadFrame() async {
        guard hasCut, let p = owner.project, var built = owner.runtime.player.built, built.duration > .zero else { frame = nil; return }
        // A picture has no HDR: made from an HDR film as it is, it would come out dark.
        if built.hdr, !built.sdrPreview {
            var mode = owner.runtime.player.previewMode
            mode.sdr = true
            guard let seen = try? await owner.runtime.media.composition(for: p, preview: mode), !Task.isCancelled else { return }
            built = seen
        }
        // A film can be shorter than one frame.
        let end = Time.max(.zero, built.duration - built.frameRate.frameDuration)
        let at = Time.min(owner.runtime.player.currentTime, end).snapped(to: built.frameRate)
        guard let image = try? await FrameCapture.timelineFrame(built, at: at, maxWidth: 640), !Task.isCancelled else { return }
        frame = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    var tile: Tile? { tiles.first { $0.id == preset } }
    var file: URL { folder.appendingPathComponent(name.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "-")).appendingPathExtension(tile?.container ?? "mp4") }
    var needsName: Bool { name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var ready: Bool { hasCut && !isBusy && !checking && tile != nil && !needsName && gone == 0 && (missing == 0 || draft || mac != nil) }

    /// Presets, Macs and footage as they are now.
    func refresh() {
        let p = owner.project, s = owner.runtime.editor.settings.current
        if revision != owner.revision { revision = owner.revision }
        if hasProject != (p != nil) { hasProject = p != nil }
        let cut = (p?.duration ?? .zero) > .zero
        if cut != hasCut { hasCut = cut }
        if given != p?.id.raw {
            if given != nil { posting?.stopWaiting() }
            (given, name, preset, chosen, draft, recent, refused) = (p?.id.raw, p?.name ?? "", "", false, false, [], [:])
        }
        refreshDigest()
        let shape = p.map { CGFloat($0.settings.width) / CGFloat(max(1, $0.settings.height)) } ?? 1
        // Those of the film's own shape first.
        let all = s.exportPresets.map { id, e -> Tile in
            let w = e.width ?? p?.settings.width ?? 0, h = e.height ?? p?.settings.height ?? 0, fps = e.frameRate?.fps ?? p?.settings.frameRate.fps ?? 0
            let codec = switch e.videoCodec { case .hevc: "HEVC"; case .h264: "H.264"; case .prores422hq: "ProRes"; case .prores4444: "ProRes 4444" }
            return Tile(id: id, facts: w > 0 ? "\(w) × \(h)" : "As the project", more: (fps > 0 ? "\(fps) fps · " : "") + codec, shape: w > 0 ? CGFloat(w) / CGFloat(max(1, h)) : shape, container: e.container.rawValue, isMaster: [.prores422hq, .prores4444].contains(e.videoCodec), summary: e.summary ?? "")
        }.sorted { a, b in
            let x = abs(a.shape - shape) < 0.02, y = abs(b.shape - shape) < 0.02
            // Files to go on working with come after those to show.
            return x != y ? x : a.isMaster != b.isMaster ? b.isMaster : a.id < b.id
        }
        if all != tiles { tiles = all }
        // The one used last, where it suits this film.
        if tile == nil || (!chosen && abs((tile?.shape ?? 0) - shape) >= 0.02) { preset = [owner.memory.exportPreset, "reel", "youtube"].compactMap { $0 }.first { id in all.contains { $0.id == id && abs($0.shape - shape) < 0.02 } } ?? all.first?.id ?? "" }
        let there = s.macs.keys.sorted()
        if there != macs { macs = there }
        if let mac, !there.contains(mac) { self.mac = nil }
        let availability = (p?.mediaOnTimeline ?? []).compactMap { owner.mediaPanel.places[$0.id] }
        let previews = availability.filter { $0 == .preview }.count
        let absent = availability.filter { $0 == .missing }.count
        if missing != previews { missing = previews }
        if gone != absent { gone = absent }
        if missing == 0 && draft { draft = false }
        let only = p?.soloed?.capitalizedFirst
        if only != solo { solo = only }
    }

    /// Any export, this form's or an agent's.
    func show(_ part: Double?, _ message: String) {
        progress = part
        says = message.capitalizedFirst
        if part == nil { Task { await loadRecent() } }
    }

    func pick(_ id: String) {
        (preset, chosen) = (id, true)
        owner.memory.exportPreset = id
    }

    func choose() {
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles, panel.canCreateDirectories, panel.directoryURL) = (true, false, true, folder)
        (panel.message, panel.prompt) = ("Where to put the finished film", "Choose")
        Task {
            guard await Sheets.run(panel, on: owner.window, about: owner) == .OK, let u = panel.url else { return }
            folder = u
            owner.memory.exportFolder = u.path
        }
    }

    /// Start from Post with the same preset, destination and replace question as Export.
    func startDraft() { start(newDraft: true) }

    func start(newDraft: Bool = false) {
        guard ready, let window = owner.window else { return }
        let to = file, project = given
        guard FileManager.default.fileExists(atPath: to.path) else { return run(to, over: false, newDraft: newDraft) }
        let a = NSAlert()
        a.messageText = "Replace \(to.lastPathComponent)?"
        a.informativeText = "There is a file with this name in \(folder.lastPathComponent) already. The new film takes its place."
        a.addButton(withTitle: "Cancel")
        a.addButton(withTitle: "Replace").hasDestructiveAction = true
        Task {
            guard await Sheets.run(a, on: window, about: owner) == .alertSecondButtonReturn,
                  project == given, to == file, ready else { return }
            run(to, over: true, newDraft: newDraft)
        }
    }

    private func run(_ to: URL, over: Bool, newDraft: Bool) {
        guard let session = owner.openSession, let film = owner.project, film.id.raw == given else { return }
        let version = film.version ?? film.lastVersion
        // The notice comes when they are elsewhere. They are asked once, by the Mac, and only for an export of their own.
        Notices.ask()
        if newDraft {
            guard let posting, posting.draft == nil else { return }
            posting.new()
            posting.draft?.title = to.deletingPathExtension().lastPathComponent
            guard posting.leave() else { return }
            posting.waitForExport()
        }
        follow(to, over: over, preset: preset, on: mac, draft: draft, in: session, for: posting?.exportStarts()) { now, _ in
            guard (now.version ?? now.lastVersion) == version else { throw Self.another }
        }
    }

    private nonisolated static let another = EditorError(.conflict, "Another version came up meanwhile, so nothing was exported. Try again")

    /// Exports and says what came of it. `wait`: the draft that gets the film; nil: none does.
    /// `check` is asked about the cut and the preset at the moment the export takes them.
    private func follow(_ to: URL, over: Bool, preset: String, on mac: String?, draft: Bool, format: [String: JSONValue] = [:], in session: EditorSession, for wait: PostModel.Wait?,
                        check: @escaping @Sendable (Project, ExportPreset?) throws -> Void) {
        guard let of = given else { return }
        let book = book
        if case .failed(let why) = end, owner.message?.0 == ShareProblem.export(why).remedy {
            owner.show("")
        }
        ends[of] = nil
        (progress, says) = (0, "Starting")
        Task {
            let r = await owner.holding(session) {
                await owner.startExport(path: to.path, preset: preset, overwrite: over, reveal: false, on: mac, draft: draft, format: format, check: check)
            }
            progress = nil
            switch r {
            case .done(let made):
                let path = made.file.path
                if let wait {
                    // The job says which file it made, of which cut. Another one at its place is not
                    // used for it, and neither is one that the list knows as another cut.
                    let isIt = await PatientReads.shared.ask(file: path) { () -> Bool in
                        guard made.file.isItself else { return false }
                        guard let listed = book.record(of: path) else { return true }
                        return listed.digest == made.digest
                    }
                    let added = isIt == true ? await posting?.exported(made.file, for: wait) ?? false : false
                    posting?.ended(wait)
                    if !added { owner.show("\(made.file.name) is in \(made.file.url.deletingLastPathComponent().lastPathComponent). The draft it was for did not take it") }
                }
                ends[of] = .done(path)
                await loadRecent()
            case .stopped:
                ends[of] = .stopped
                posting?.ended(wait)
            case .failed(let why):
                ends[of] = .failed(why)
                posting?.ended(wait, why)
                let tab = owner.here == .share ? owner.sharePlace.tab : nil
                let visible = (tab == "Export" && of == given) || (tab == "Post" && wait != nil && posting?.draft?.id == wait?.draft && posting?.draftProblem == .export(why))
                if !visible { owner.show(ShareProblem.export(why).remedy) }
            }
        }
    }

    private var posting: PostModel? { (NSApp.delegate as? AppDelegate)?.posting }
    /// The draft that gets the film, by its name.
    var goesInto: String? {
        guard let posting, let draft = posting.posts.first(where: { posting.waits($0.id) }) else { return nil }
        return draft.title.isEmpty ? "your draft" : "the draft “\(draft.title)”"
    }

    func stop() { owner.cancelExport() }
    /// Solo off on every track, as one step.
    func hearAll() {
        guard let p = owner.project else { return }
        Task { await owner.perform(p.tracks.filter(\.solo).map { SetTrack(id: $0.id, solo: false) }, in: owner.openSession) }
    }
    func find() { (NSApp.delegate as? AppDelegate)?.findFootage(nil) }
    /// Whether the file is still the one that is shown, asked right before something is done with it.
    /// Says so when not, and when its disk doesn't answer. The window goes on meanwhile.
    func available(_ file: ShownFile) async -> Bool {
        switch await file.isThere() {
        case true?: return true
        case false?:
            owner.show("\(file.name) was moved, replaced or deleted. Reconnect its drive or export it again.")
            Task { await loadRecent() }
        case nil: owner.show(file.noAnswer)
        }
        return false
    }
    func use(_ file: ShownFile, _ act: @escaping () -> Void) { Task { if await available(file) { act() } } }
    /// A draft with the film in it. Nothing goes out before the person looks it over.
    func post(_ file: ShownFile) {
        use(file) { [owner, posting] in
            posting?.new([file.path], mark: file.mark)
            owner.go(to: .share, tab: "Post")
        }
    }
    func toDraft(_ id: String) {
        posting?.open(id)
        owner.go(to: .share, tab: "Post")
    }

    /// The newest draft with this film in it. Where another file took its place, a draft can hold that one.
    func draft(holding e: ShareExport) -> String? {
        posting?.posts.first { p in p.isDraft && p.parts.contains { $0.file == e.path && (!e.gone || Editor.fits($0.fingerprint ?? "", e.record.fingerprint)) } }?.id
    }

    /// The film has to be a file before it can be sent to anyone.
    func toSend() {
        owner.go(to: .share, tab: "Export")
        owner.show("Export the film first. Then choose Share… beside it")
    }

    // MARK: again

    var canExportAgain: Bool { hasCut && !isBusy && !checking && gone == 0 }
    /// It is being found out which Mac can make a film again.
    private(set) var checking = false
    #if DEBUG
    /// The self-test changes something in between.
    @ObservationIgnored var hold: (() async -> Void)?
    #endif
    /// Why a film was not made again, by its export, until it is tried once more.
    private(set) var refused: [String: String] = [:]

    /// What is in the way of making this film once more, or nil.
    func whyNotAgain(_ r: ExportRecord) -> String? {
        let film = r.package.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? "its project"
        guard let p = owner.project, p.id.raw == r.project else { return "Open \(film) to export it again." }
        guard r.film(in: p) != nil else { return "Its version \(r.versionName.map { "“\($0)” " } ?? "")was removed. Export the film as it is now from Share › Export." }
        guard r.isShown(in: p) else { return "It was made from version \(r.versionName ?? "A"). Go to that version to export it again." }
        guard let preset = r.preset, owner.runtime.editor.settings.current.exportPresets[preset] != nil else { return "Its preset is gone. Export the film with another one." }
        return nil
    }

    /// The cut as it is now with the same preset, always from the originals and as a new file beside
    /// the old one, which stays. A post that holds the old one gets the new one, and the person's
    /// look at it starts over. Before anything changes it is clear that the film can be made.
    func again(_ e: ShareExport) { again(e.record, into: draft(holding: e), over: e.path) }

    func again(_ r: ExportRecord, into post: String?, over old: String) {
        guard canExportAgain, whyNotAgain(r) == nil, let preset = r.preset, let session = owner.openSession, let project = owner.project else { return }
        let now = owner.runtime.editor.settings.current.exportPresets[preset]
        (checking, refused[r.id]) = (true, nil)
        Task {
            defer { checking = false }
            do {
                try await owner.holding(session) {
                    let (to, mac) = try await way(to: r, project, in: session.url, over: old)
                    #if DEBUG
                    await hold?()
                    #endif
                    guard !isBusy else { throw EditorError(.conflict, "Another export is running. Try again when it is done.") }
                    guard owner.openSession === session, hasCut, gone == 0 else { throw EditorError(.conflict, "The project changed meanwhile, so nothing was exported.") }
                    if let post, posting?.waitToReplace(old, in: post) != true { throw EditorError(.conflict, "The post has another video by now.") }
                    // The question about the post closes: what it was about is not what will go out.
                    posting?.confirming = nil
                    var format: [String: JSONValue] = [:]
                    if let was = r.format, let now, was != now { format = Self.fields(was.filled(where: now, for: project.settings)) }
                    Notices.ask()
                    follow(to, over: false, preset: preset, on: mac, draft: false, format: format, in: session, for: post == nil ? nil : posting?.exportStarts()) { cut, named in
                        guard r.isShown(in: cut) else { throw Self.another }
                        guard named == now, cut.settings == project.settings else { throw EditorError(.conflict, "The preset or the film’s format changed meanwhile, so nothing was exported. Try again") }
                    }
                }
            } catch { refused[r.id] = (error as? EditorError)?.message ?? error.localizedDescription }
        }
    }

    /// Connecting to another Mac alone may take 15 seconds. After this it is as good as off. Checks make it shorter.
    static var patience = 20.0

    /// Where the film goes, and the Mac that has the originals: nil for this one, else the one that
    /// made it before. A disk that is silent holds up nobody: after two seconds it is said.
    private func way(to r: ExportRecord, _ p: Project, in package: URL, over old: String) async throws -> (URL, String?) {
        let book = book
        let found = await PatientReads.shared.ask("for \(r.id)") { () -> (isCopy: Bool, away: [String], to: URL) in
            let away = p.mediaOnTimeline.filter { Previews.fits($0) && $0.original(package: package) == nil }
            return (r.isCopy(package), away.map(\.name), book.free(beside: URL(fileURLWithPath: old), of: r.project))
        }
        guard let (isCopy, away, to) = found else { throw EditorError(.io, "The disk with the film or its footage doesn’t answer, so nothing was started. Reconnect it and try again.") }
        if isCopy { throw EditorError(.conflict, "This is a copy of the project it was made from. Open \((r.package! as NSString).lastPathComponent) in its own folder to export it again.") }
        if away.isEmpty { return (to, nil) }
        let names = away[0] + (away.count > 1 ? " and \(away.count - 1) more" : "")
        guard let mac = r.on else { throw EditorError(.notFound, "The original\(away.count > 1 ? "s" : "") of \(names) can’t be found. Connect the disk and try again.") }
        let asks = Task { _ = try await owner.call("mac.check", ["name": .string(mac)]) }
        let limit = Task { try await Task.sleep(for: .seconds(Self.patience)); asks.cancel() }
        defer { limit.cancel() }
        do { try await asks.value } catch { throw EditorError(.notFound, "The original\(away.count > 1 ? "s" : "") of \(names) can’t be found here, and \(mac) doesn’t answer. Connect the disk or that Mac and try again.") }
        return (to, mac)
    }

    /// The format as `export.start` takes it, for a preset that was changed since.
    private static func fields(_ p: ExportPreset) -> [String: JSONValue] {
        var o = (try? JSONValue(encoding: p))?.objectValue ?? [:]
        o["summary"] = nil
        if let r = p.frameRate { o["frameRate"] = .number(Double(r.fps)) }
        return o.filter { $0.value != .null }
    }
}

extension ShownFile {
    var noAnswer: String { "The disk with \(name) doesn’t answer. Reconnect it and try again." }
}

struct ExportForm: View {
    @Bindable var model: ExportModel

    var body: some View {
        GeometryReader { size in
            VStack(spacing: 0) {
                ScrollView {
                    fields(compact: size.size.height < 570).padding(16)
                }
                go.padding(14)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(Color(Theme.text))
        .background(Color(Theme.pane))
        .task {
            while !Task.isCancelled {
                await model.loadRecent()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func fields(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Preset").font(Font(Theme.heading))
                    Spacer()
                    if !model.tiles.isEmpty { Button("Save as preset…") { model.presets() }.soft(.bare) }
                }
                if model.tiles.isEmpty {
                    Text("No export presets. Add one in Settings.").quiet()
                    Button("Settings…") { model.settings() }.soft()
                }
                if compact, !model.tiles.isEmpty {
                    ShareChoice("Preset", Binding { model.preset } set: { model.pick($0) }, model.tiles.map(\.id)) { id in
                        guard let t = model.tiles.first(where: { $0.id == id }) else { return id }
                        return "\(t.title) · \(t.facts) · \(t.more)"
                    }
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 138), spacing: 8)], alignment: .leading, spacing: 8) {
                        ForEach(model.tiles) { PresetTile(tile: $0, on: model.preset == $0.id) { model.pick($0) } }
                    }
                }
                if compact, let tile = model.tile {
                    Text(tile.purpose).quiet()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            part("Name and folder") {
                HStack(spacing: 8) {
                    TextField("Name", text: $model.name).softInput()
                    Text(".\(model.tile?.container ?? "mp4")").quiet()
                }
                HStack(spacing: 8) {
                    Image(systemName: "folder").foregroundStyle(Color(Theme.quiet))
                    Text(model.folder.lastPathComponent).lineLimit(1).truncationMode(.middle).help(model.folder.path)
                    Spacer()
                    Button("Change…") { model.choose() }.soft()
                }
            }
            HStack {
                Text("Export on").quiet()
                if model.macs.isEmpty { Text("This Mac") }
                else { ShareChoice("Export on", $model.mac, [nil] + model.macs.map(Optional.some)) { $0 ?? "This Mac" } }
                Spacer()
                Button("Save frame…") { model.saveFrame() }.soft(.bare).disabled(!model.hasCut)
            }
            if model.mac != nil { Text("Keep the other Mac awake and connected until the file arrives.").quiet() }
            ShareFootageWarning(model: model)
            if !past.isEmpty || model.recent.isEmpty {
                part("Recent exports") {
                    if model.recent.isEmpty { Text("No exports yet.").quiet() }
                    ForEach(past) { ShareExportRow(model: model, export: $0) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var past: [ShareExport] {
        if case .done(let path) = model.end, model.progress == nil, model.recent.first?.path == path { return Array(model.recent.dropFirst()) }
        return model.recent
    }

    @ViewBuilder private var go: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let p = model.progress {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack { Text("Exporting \(Int(p * 100))%").font(Font(Theme.digits(13, .semibold))); Spacer(); Text(model.says).quiet(11).lineLimit(1) }
                        // The system's bar glides after its number and says less than it.
                        Capsule().fill(Color(Theme.control)).frame(height: 5).overlay(alignment: .leading) {
                            GeometryReader { g in Capsule().fill(Color(Theme.main)).frame(width: max(5, g.size.width * p)) }
                        }
                        .accessibilityHidden(true)
                    }
                    Button("Stop") { model.stop() }.soft()
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 52)
                .background(Color(Theme.raised), in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
            } else if !model.hasCut {
                HStack {
                    Text("There’s nothing in the cut to export yet.").quiet()
                    Spacer(minLength: 0)
                    Button("Add a clip in Edit") { model.edit() }.soft(.main)
                }
            } else {
                ShareSoundWarning(model: model)
                HStack(spacing: 10) {
                    if model.needsName { Text("Give the film a name.").quiet() }
                    else if let d = model.goesInto { Text("Goes into \(d) when it is done").quiet(11).lineLimit(2) }
                    Spacer(minLength: 0)
                    Button("Export") { model.start() }.soft(.main).disabled(!model.ready)
                }
            }
            if model.progress == nil { result }
        }
    }

    @ViewBuilder private var result: some View {
        switch model.end {
        case .done(let path):
            if let result = model.recent.first, result.path == path {
                ShareExportRow(model: model, export: result).id(result.id)
            }
        case .stopped: Text("Stopped. What was finished is kept for next time.").quiet().fixedSize(horizontal: false, vertical: true)
        case .failed(let why): ShareFailure(problem: .export(why))
        case nil: EmptyView()
        }
    }

    private func part(_ name: String, @ViewBuilder _ c: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(name).font(.system(size: 15, weight: .semibold))
            c()
        }
    }
}

struct ShareFootageWarning: View {
    @Bindable var model: ExportModel

    var body: some View {
        if model.gone > 0 {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(model.gone) file\(model.gone == 1 ? " is" : "s are") missing. Find \(model.gone == 1 ? "it" : "them") before you export.").fixedSize(horizontal: false, vertical: true)
                Button("Find missing files…") { model.find() }.soft()
            }
        }
        if model.missing > 0 {
            VStack(alignment: .leading, spacing: 4) {
                ShareToggle(isOn: $model.draft).fixedSize()
                Text("\(model.missing) original\(model.missing == 1 ? " is" : "s are") not connected. A draft uses the small previews in \(model.missing == 1 ? "its" : "their") place.").quiet(11).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Both ways to start an export need the same warning next to the button.
struct ShareSoundWarning: View {
    let model: ExportModel

    var body: some View {
        if let solo = model.solo {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(solo).").fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Turn solo off") { model.hearAll() }.soft().fixedSize()
            }
        }
    }
}

private struct PresetTile: View {
    let tile: ExportModel.Tile, on: Bool
    let pick: (String) -> Void
    @State private var hovered = false

    var body: some View {
        Button { pick(tile.id) } label: {
            HStack(alignment: .center, spacing: 8) {
                // The picture's shape, at one area for all.
                RoundedRectangle(cornerRadius: 2, style: .continuous).strokeBorder(Color(on ? Theme.text : Theme.quiet), lineWidth: 1.5)
                    .frame(width: 20 * sqrt(tile.shape), height: 20 / sqrt(max(0.1, tile.shape)))
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(tile.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(tile.purpose).font(.system(size: 11)).lineLimit(1)
                    Text(tile.facts).font(Font(Theme.digits(11, .regular))).foregroundStyle(Color(Theme.quiet)).lineLimit(1)
                    Text(tile.more).font(.system(size: 11)).foregroundStyle(Color(Theme.quiet)).lineLimit(1)
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(on ? Theme.controlHover : hovered ? Theme.control : Theme.raised), in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Color(Theme.text), lineWidth: on ? 1.5 : 0) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(tile.summary)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
