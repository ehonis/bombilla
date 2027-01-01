import Foundation
import EditorCore
import EditorKit

/// Only the save panel can authorize replacement. Build and close the new
/// package on the destination volume before moving the old one to Trash.
enum WelcomeReplace {
    static func prepare(at url: URL, settings: ProjectSettings) async throws {
        let fm = FileManager.default
        let name = url.deletingPathExtension().lastPathComponent
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink == false,
              (try? WelcomeFilm.snapshot(url)) != nil else {
            throw EditorError.invalid("That name belongs to something other than a Bombilla project. Choose another name.")
        }
        let lock = url.appendingPathComponent(".lock").path
        let fd = Darwin.open(lock, O_CREAT | O_RDWR | O_NOFOLLOW, 0o644)
        guard fd >= 0 else { throw EditorError.invalid("Cannot check whether \(name) is open. Choose another name.") }
        defer { Darwin.close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw EditorError.invalid("\(name) is open. Close it first.")
        }

        let folder = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? fm.removeItem(at: folder) }
        let fresh = folder.appendingPathComponent(url.lastPathComponent)
        let session = try Editor.newPackage(at: fresh, name: name, settings: settings)
        try await session.close()
        // Another save panel could have replaced the directory while we
        // prepared the film. Only move the package whose lock we hold.
        var held = stat(), current = stat()
        guard fstat(fd, &held) == 0, lstat(lock, &current) == 0,
              held.st_dev == current.st_dev, held.st_ino == current.st_ino else {
            throw EditorError.invalid("The project changed. Choose where to save it again.")
        }
        var trash: NSURL?
        try fm.trashItem(at: url, resultingItemURL: &trash)
        do {
            try fm.moveItem(at: fresh, to: url)
        } catch {
            guard let trash, (try? fm.moveItem(at: trash as URL, to: url)) != nil else {
                throw EditorError.invalid("Could not put the old film back. Recover \(name) from the Trash.")
            }
            throw EditorError.invalid("Could not save the new film. The old film is back in its folder.")
        }
    }
}
