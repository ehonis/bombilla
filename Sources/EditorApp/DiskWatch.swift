import AppKit
import DiskArbitration
import EditorKit

/// Lets go of a card's files when it is about to be ejected, from here or in
/// Finder: while the player held one open, macOS would refuse.
final class DiskWatch: @unchecked Sendable {
    private let session = DASessionCreate(nil)
    private let queue = DispatchQueue(label: "bombilla.disks")
    private let change: @MainActor (_ leaving: Bool) async -> Void

    /// Written outside `init`, which runs on the main actor: this runs on `queue`.
    private static let asked: DADiskUnmountApprovalCallback = { disk, context in
        guard let context, let d = DADiskCopyDescription(disk) as? [CFString: Any], let url = d[kDADiskDescriptionVolumePathKey] as? URL else { return nil }
        Unmanaged<DiskWatch>.fromOpaque(context).takeUnretainedValue().leaving(url.path)
        return nil
    }

    /// `change` is called when a disk is leaving, before it goes, and when one came or went.
    @MainActor
    init(_ change: @escaping @MainActor (_ leaving: Bool) async -> Void) {
        self.change = change
        guard let session else { return }
        DASessionSetDispatchQueue(session, queue)
        DARegisterDiskUnmountApprovalCallback(session, nil, Self.asked, Unmanaged.passUnretained(self).toOpaque())
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                if let u = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL { Disks.stayed(u.path) }
                Task { @MainActor in await self?.change(false) }
            }
        }
    }

    /// Runs on the queue the system waits for, so the disk goes only after its files are closed.
    private func leaving(_ path: String) {
        Disks.leaving(path)
        let done = DispatchSemaphore(value: 0)
        Task { @MainActor in await self.change(true); done.signal() }
        _ = done.wait(timeout: .now() + 4)
        // Something else may have kept it; then it is here as before.
        queue.asyncAfter(deadline: .now() + 15) {
            guard Disks.stayed(path) else { return }
            Task { @MainActor in await self.change(false) }
        }
    }
}
