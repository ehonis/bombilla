import Foundation

/// Keeps this Mac from sleeping by itself while an export runs, whoever started it. The display may
/// still turn off.
struct Awake {
    private let token: NSObjectProtocol

    init(_ why: String) { token = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: why) }

    func end() { ProcessInfo.processInfo.endActivity(token) }
}
