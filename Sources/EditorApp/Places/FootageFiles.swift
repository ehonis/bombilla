import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    /// Both file buttons in Footage and File › Import while there.
    func importToPool(_ urls: [URL]) async {
        guard let session = openSession else { return }
        do {
            let result = try await call("media.import", ["paths": .array(urls.map { .string($0.path) })])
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
            if let failed = result["failed"]?.arrayValue, !failed.isEmpty {
                let names = failed.compactMap { $0["path"]?.stringValue }.map { ($0 as NSString).lastPathComponent }
                show("Couldn’t import \(names.joined(separator: ", ")). Choose another copy.")
            }
        } catch { show("Couldn’t import those files. Check the drive and try again.") }
    }

    func locate(_ asset: MediaAsset, at url: URL) async {
        do {
            _ = try await call("media.relink", ["id": .string(asset.id.raw), "path": .string(url.path)])
            mediaPanel.lookAgain()
        } catch {
            if await retryFootage("Couldn’t use that file. Choose another copy.", asset.name, "Locate…", error) {
                mediaPanel.locate(asset)
            }
        }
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
