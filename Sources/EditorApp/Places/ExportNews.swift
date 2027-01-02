import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// What the Mac shows of an export outside the window: progress on the Dock icon, and a notice when
/// one is through while the person is in another app. The same for the person's and an agent's.
@MainActor final class ExportNews {
    #if DEBUG
    /// The self-test cannot send the app to the back for sure.
    static var away: () -> Bool = { !NSApp.isActive }
    #else
    private static func away() -> Bool { !NSApp.isActive }
    #endif
    private let jobs: JobCenter
    private var told = Set<String>()
    private var task: Task<Void, Never>?

    init(_ jobs: JobCenter) {
        self.jobs = jobs
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.look()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func look() async {
        for job in await jobs.list() where job.kind == "export" && job.state != .running && told.insert(job.id).inserted {
            // In front, the window says it.
            guard Self.away(), let (title, body) = Self.words(job) else { continue }
            Notices.exported(title, body, id: job.id, about: Self.about(job))
        }
    }

    /// Which film it is, for the click: it can come when another project is open, or after a restart.
    static func about(_ job: JobCenter.Info) -> [String: String] {
        var o: [String: String] = [:]
        for key in ["path", "projectId", "project"] { o[key] = job.about?[key]?.stringValue }
        // As the job put it there. "" where that could not be read: then nothing says which file it is.
        if job.state == .done { o["mark"] = job.result?["mark"]?.stringValue ?? "" }
        return o
    }

    /// Nothing for one the person stopped.
    static func words(_ job: JobCenter.Info) -> (String, String)? {
        switch job.state {
        case .done:
            let file = ((job.result?["path"] ?? job.about?["path"])?.stringValue as NSString?)?.lastPathComponent ?? "The film"
            if let w = job.result?["warnings"]?.arrayValue?.first?.stringValue { return ("\(file) is exported, with a warning", w.capitalizedFirst) }
            return ("\(file) is exported", "Click to see it in Share.")
        case .failed: return ("The export failed", ShareProblem.export(job.error ?? "").remedy)
        default: return nil
        }
    }
}

/// The Dock icon with a bar while an export runs.
@MainActor final class DockProgress: NSView {
    private(set) static var shown: Double?
    private static let view = DockProgress(frame: NSRect(x: 0, y: 0, width: 128, height: 128))

    static func show(_ part: Double?) {
        // Each new picture goes to the Dock: only when it is another one.
        let next = part.map { ($0 * 100).rounded() / 100 }
        guard next != shown else { return }
        shown = next
        NSApp.dockTile.contentView = next == nil ? nil : view
        view.needsDisplay = true
        NSApp.dockTile.display()
    }

    override func draw(_ dirty: NSRect) {
        NSApp.applicationIconImage.draw(in: bounds)
        guard let part = Self.shown else { return }
        let bar = NSRect(x: 14, y: 12, width: bounds.width - 28, height: 12)
        func capsule(_ r: NSRect, _ c: NSColor) { c.setFill(); NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill() }
        capsule(bar.insetBy(dx: -2, dy: -2), Theme.ground)
        capsule(bar, Theme.controlHover)
        capsule(NSRect(x: bar.minX, y: bar.minY, width: max(bar.height, bar.width * part), height: bar.height), Theme.main)
    }
}
