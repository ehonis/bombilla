import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    /// Both file buttons in Footage and File › Import while there, for the project they were chosen in.
    func importToPool(_ urls: [URL], in session: EditorSession) async {
        do {
            let result = try await holding(session) { try await call("media.import", ["paths": .array(urls.map { .string($0.path) })]) }
            await load(session)
            guard openSession === session else { return }
            let added = result["added"]?.arrayValue ?? []
            let chosen = added.isEmpty ? result["alreadyInPool"]?.arrayValue ?? [] : added
            let ids = chosen.compactMap { $0["id"]?.stringValue }.map { EntityID($0) }
            if !ids.isEmpty {
                mediaPanel.browser.showAll()
                mediaPanel.select(ids)
                if here == .footage, !footagePlace.card.busy {
                    footagePlace.card.showProject()
                    footagePlace.card.browser.grid.revealPicked()
                }
            }
            sayFailed(result)
        } catch {
            show(await isOpen(session) ? "Couldn’t import those files. Check the drive and try again." : "Another project is open now, so no files were imported.")
        }
    }

    /// Names the files that `media.import` could not read.
    func sayFailed(_ result: JSONValue) {
        let names = (result["failed"]?.arrayValue ?? []).compactMap { $0["path"]?.stringValue }.map { ($0 as NSString).lastPathComponent }
        if !names.isEmpty { show("Couldn’t import \(names.joined(separator: ", ")). Choose another copy.") }
    }

    /// A copy of a project has the same files in it, by the same ids. Only the one that was asked about changes.
    func locate(_ asset: MediaAsset, at url: URL, in session: EditorSession) async {
        do {
            _ = try await holding(session) { try await call("media.relink", ["id": .string(asset.id.raw), "path": .string(url.path)]) }
            if await isOpen(session) { mediaPanel.lookAgain() }
        } catch {
            guard await isOpen(session) else { return show("Another project is open now, so \(asset.name) was not replaced.") }
            if await retryFootage("Couldn’t use that file. Choose another copy.", asset.name, "Locate…", error) {
                mediaPanel.locate(asset, in: session)
            }
        }
    }

    /// Whether this is still the project that is open. The window learns of another one a moment later.
    private func isOpen(_ session: EditorSession) async -> Bool {
        await runtime.editor.session === session && openSession === session
    }

    func checkMac(_ name: String) async {
        repeat {
            show("Checking \(name)…")
            do {
                let r = try await call("mac.check", ["name": .string(name)])
                show("\(name) answers: Bombilla \(r["version"]?.stringValue ?? ""), \(Int(r["freeGB"]?.doubleValue ?? 0)) GB free")
                return
            } catch {
                show("")
                guard await retryFootage("Can’t reach \(name).", "Wake the Mac and check its connection.", "Try again", error) else { return }
            }
        } while true
    }

    private func retryFootage(_ message: String, _ help: String, _ retry: String, _ error: Error) async -> Bool {
        let sheet = NSAlert()
        sheet.messageText = message
        sheet.informativeText = help
        sheet.addButton(withTitle: retry)
        sheet.addButton(withTitle: "Cancel")
        sheet.addButton(withTitle: "Details")
        let answer = await Sheets.run(sheet, on: window, about: self)
        guard answer == .alertThirdButtonReturn else { return answer == .alertFirstButtonReturn }
        let details = NSAlert()
        details.messageText = message
        details.informativeText = ShareProblem(message, error).detail
        details.addButton(withTitle: retry)
        details.addButton(withTitle: "Cancel")
        return await Sheets.run(details, on: window, about: self) == .alertFirstButtonReturn
    }
}
