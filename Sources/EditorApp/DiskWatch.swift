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
        return Unmanaged<DiskWatch>.fromOpaque(context).takeUnretainedValue().leaving(url.path)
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

    /// Wait off the main thread. AVFoundation can still be releasing a file
    /// when the old item has left the player.
    private func leaving(_ path: String) -> Unmanaged<DADissenter>? {
        let start = DispatchTime.now(), deadline = start + 4
        let attempt = Disks.leaving(path)
        let done = DispatchSemaphore(value: 0)
        var volume = stat()
        let device = stat(path, &volume) == 0 ? volume.st_dev : nil
        let trace = ProcessInfo.processInfo.environment["BOMBILLA_TRACE_EJECT"] == "1"
        let before = trace ? device.map(Self.openFiles) : nil
        Task { @MainActor in await self.change(true); done.signal() }
        let changed = done.wait(timeout: deadline) == .success
        let closed = changed && (device.map { Self.waitForClose($0, until: deadline) } ?? true)
        if trace {
            let elapsed = (DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
            let after = device.map(Self.openFiles)
            NSLog("eject: \(before ?? -1) files open before, \(after ?? -1) after, readers stopped: \(changed), approved: \(closed) in \(elapsed) ms")
        }
        // Something else may have kept it; then it is here as before.
        queue.asyncAfter(deadline: .now() + (closed ? 15 : 0)) {
            guard Disks.stayed(path, attempt: attempt) else { return }
            Task { @MainActor in await self.change(false) }
        }
        return closed ? nil : Unmanaged.passRetained(DADissenterCreate(nil, DAReturn(truncatingIfNeeded: kDAReturnBusy), nil))
    }

    private static func waitForClose(_ device: dev_t, until deadline: DispatchTime) -> Bool {
        guard openFiles(device) != 0 else { return true }
        let done = DispatchSemaphore(value: 0)
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now(), repeating: .milliseconds(10))
        timer.setEventHandler { if openFiles(device) == 0 { done.signal() } }
        timer.resume()
        defer { timer.cancel() }
        return done.wait(timeout: deadline) == .success
    }

    private static func openFiles(_ device: dev_t) -> Int {
        var info = stat()
        return (0..<getdtablesize()).count { fstat($0, &info) == 0 && info.st_dev == device }
    }
}
