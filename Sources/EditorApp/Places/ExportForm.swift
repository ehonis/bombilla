import AppKit
import EditorCore
import EditorKit
import SwiftUI

/// What Share › Export shows and does. The export itself is export.start, as for an agent.
@MainActor @Observable
final class ExportModel {
    struct Tile: Identifiable, Equatable {
        var title: String { id == "youtube" ? "YouTube" : id.capitalizedFirst }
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
    /// `inDraft`: the draft that waited for it has it.
    enum End: Equatable { case done(String, inDraft: String?), stopped, failed(String) }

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
    private(set) var progress: Double?
    private(set) var says = ""
    private(set) var exportingDraft: String?
    /// What became of the last export of each project.
    private var ends: [String: End] = [:]
    /// Of the one that is open. What was made of another says nothing here.
    var end: End? { given.flatMap { ends[$0] } }
    /// Jobs include exports started by an agent. Only the newest result at a
    /// given path still describes the file that can be opened.
    private(set) var recent: [ShareExport] = []
    func loadRecent() async {
        var paths = Set<String>()
        let jobs = await owner.runtime.jobs.list()
        let latest = jobs.compactMap(ShareExport.init).sorted { $0.date > $1.date }
            .filter { paths.insert($0.path).inserted && $0.project == given }
        if recent != latest { recent = latest }
        refreshDigest()
    }

    private func refreshDigest() {
        guard !recent.isEmpty, owner.here == .share else { return }
        let digest = try? owner.project?.renderDigest()
        if renderDigest != digest { renderDigest = digest }
    }

    func verify(_ path: String) async throws -> String {
        guard let project = given, recent.contains(where: { $0.path == path && $0.project == project }) else {
            throw EditorError(.conflict, "Choose an export of the open project.")
        }
        let facts = try await owner.call("export.verify", ["path": .string(path)])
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
        folder = kept ?? FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser
    }

    var tile: Tile? { tiles.first { $0.id == preset } }
    var file: URL { folder.appendingPathComponent(name.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "-")).appendingPathExtension(tile?.container ?? "mp4") }
    var needsName: Bool { name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var ready: Bool { hasCut && progress == nil && exportingDraft == nil && tile != nil && !needsName && gone == 0 && (missing == 0 || draft || mac != nil) }

    /// Presets, Macs and footage as they are now.
    func refresh() {
        let p = owner.project, s = owner.runtime.editor.settings.current
        if hasProject != (p != nil) { hasProject = p != nil }
        let cut = (p?.duration ?? .zero) > .zero
        if cut != hasCut { hasCut = cut }
        if given != p?.id.raw {
            if given != nil { posting?.stopWaiting() }
            (given, name, preset, chosen, draft, recent) = (p?.id.raw, p?.name ?? "", "", false, false, [])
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
        guard let of = given else { return }
        if newDraft {
            guard let posting, posting.draft == nil else { return }
            posting.new()
            posting.draft?.title = to.deletingPathExtension().lastPathComponent
            guard posting.leave() else { return }
            posting.waitForExport()
        }
        let target = posting?.waiting?.id
        exportingDraft = target
        let preset = preset, mac = mac, draft = draft
        if case .failed(let why) = end, owner.message?.0 == ShareProblem.export(why).remedy {
            owner.show("")
        }
        ends[of] = nil
        (progress, says) = (0, "Starting")
        Task {
            let r = await owner.startExport(path: to.path, preset: preset, overwrite: over, reveal: false, on: mac, draft: draft)
            defer { exportingDraft = nil }
            progress = nil
            switch r {
            case .done(let path):
                let added = await posting?.exported(path, to: target) ?? false
                ends[of] = .done(path, inDraft: added ? target : nil)
                await loadRecent()
            case .stopped:
                ends[of] = .stopped
                posting?.stopWaiting()
            case .failed(let why):
                ends[of] = .failed(why)
                posting?.exportFailed(why, for: target)
                let tab = owner.here == .share ? owner.sharePlace.tab : nil
                let visible = (tab == "Export" && of == given) || (tab == "Post" && target != nil && posting?.draft?.id == target && posting?.draftProblem == .export(why))
                if !visible { owner.show(ShareProblem.export(why).remedy) }
            }
        }
    }

    private var posting: PostModel? { (NSApp.delegate as? AppDelegate)?.posting }
    /// The draft that gets the film, by its name.
    var goesInto: String? { posting?.waiting.map { $0.title.isEmpty ? "your draft" : "the draft “\($0.title)”" } }

    func stop() { owner.cancelExport() }
    /// Solo off on every track, as one step.
    func hearAll() {
        guard let p = owner.project else { return }
        Task { await owner.perform(p.tracks.filter(\.solo).map { SetTrack(id: $0.id, solo: false) }, in: owner.openSession) }
    }
    func find() { (NSApp.delegate as? AppDelegate)?.findFootage(nil) }
    private func available(_ path: String) -> Bool {
        guard FileManager.default.isReadableFile(atPath: path) else {
            owner.show("Can’t find \((path as NSString).lastPathComponent). Reconnect its drive or export it again.")
            return false
        }
        return true
    }
    func reveal(_ path: String) {
        if available(path) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
    }
    /// A draft with the film in it. Nothing goes out before the person looks it over.
    func post(_ path: String) {
        guard available(path), let app = NSApp.delegate as? AppDelegate else { return }
        app.posting.new([path])
        owner.go(to: .share, tab: "Post")
    }
    func toDraft(_ id: String) {
        posting?.open(id)
        owner.go(to: .share, tab: "Post")
    }

    func hasDraft(_ id: String, _ path: String) -> Bool {
        posting?.posts.contains { $0.id == id && $0.isDraft && $0.parts.contains { $0.file == path } } == true
    }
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
                    if model.recent.isEmpty { Text("No exports this session.").quiet() }
                    ForEach(past) { ShareExportRow(model: model, export: $0) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var past: [ShareExport] {
        if case .done(let path, _) = model.end, model.progress == nil, model.recent.first?.path == path { return Array(model.recent.dropFirst()) }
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
        case .done(let path, let inDraft):
            if let result = model.recent.first, result.path == path {
                ShareExportRow(model: model, export: result, inDraft: inDraft).id(result.id)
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
