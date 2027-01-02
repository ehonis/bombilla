import AppKit
import EditorCore
import EditorKit
import MediaEngine
import UniformTypeIdentifiers

extension MainWindowController {
    /// Wait for this particular project to reach the window before adding
    /// the files. Another project may have been opened in the meantime.
    func startFilm(at url: URL, preset: String, in place: PlaceName?, files: [URL], card: Footage.Card?) async {
        guard await maySwitchFilms() else { return }
        let made: JSONValue?
        var entry = stat()
        if url.pathExtension == "bombilla", lstat(url.path, &entry) == 0 {
            guard let settings = runtime.editor.settings.current.projectPresets[preset] else {
                show("Choose an available preset.")
                return
            }
            do {
                try await WelcomeReplace.prepare(at: url, settings: settings)
            } catch let error as EditorError where error.code == .invalid {
                sayFailure("project.create", error, .object(["path": .string(url.path)]))
                return
            } catch {
                show("Could not replace the film. Check the folder and free space, or choose another name.")
                return
            }
            made = await callTool("project.open", .object(["path": .string(url.path)]))
        } else {
            made = await callTool("project.create", .object(["path": .string(url.path), "preset": .string(preset)]))
        }
        guard let made, let place, let session = await runtime.editor.session, session.url.path == Editor.packageURL(url.path).path,
              let id = made["id"]?.stringValue else { return }
        guard await until(3, { self.openSession === session && self.project?.id.raw == id }), go(to: place) else {
            show("The project changed. Open the new film to bring in footage.")
            return
        }
        if !files.isEmpty { await importAndAppend(files, in: session) }
        if place == .footage {
            if let card { footagePlace.card.open(.init(title: card.name, path: card.path)) }
            else { footagePlace.card.chooseFolder() }
        }
    }

    /// The window accepts Finder drops over the rail and title bar too.
    private func footage(_ sender: NSDraggingInfo) -> [URL] {
        guard project == nil, !welcome.isHidden, window?.attachedSheet == nil else { return [] }
        let types = [UTType.movie, .video, .audio, .image].map(\.identifier)
        return sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: types,
        ]) as? [URL] ?? []
    }

    /// A film of ours among what is dragged: it opens, whatever else came along.
    private func film(_ sender: NSDraggingInfo) -> URL? {
        guard project == nil, !welcome.isHidden, window?.attachedSheet == nil else { return nil }
        let all = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return all.first { $0.pathExtension == "bombilla" }
    }

    @objc func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let film = film(sender)
        welcome.opens = film != nil
        welcome.receiving = film != nil || !footage(sender).isEmpty
        return welcome.receiving ? .copy : []
    }

    @objc func draggingExited(_ sender: NSDraggingInfo?) { welcome.receiving = false }

    @objc func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        welcome.receiving = false
        if let film = film(sender) {
            (NSApp.delegate as? AppDelegate)?.run("project.open", ["path": .string(film.path)])
            return true
        }
        let files = footage(sender)
        guard !files.isEmpty else { return false }
        Task { @MainActor in
            guard project == nil else { return }
            (NSApp.delegate as? AppDelegate)?.startFilm(in: .edit, files: files)
        }
        return true
    }
}
