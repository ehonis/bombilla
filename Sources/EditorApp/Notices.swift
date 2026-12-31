import Foundation
import Posting
import UserNotifications

/// Tells the person on the Mac when an agent posts something, whatever they are doing.
@MainActor enum Notices {
    private final class Clicks: NSObject, UNUserNotificationCenterDelegate {
        let open: @MainActor (String) -> Void
        init(_ open: @escaping @MainActor (String) -> Void) { self.open = open }

        nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }

        nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
            let id = r.notification.request.identifier
            await open(id)
        }
    }

    private static var clicks: Clicks?
    /// Run from the build folder there is no app to notify for, and asking for the center ends the process.
    private static var center: UNUserNotificationCenter? { Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil }

    static func start(open: @escaping @MainActor (String) -> Void) {
        clicks = Clicks(open)
        center?.delegate = clicks
    }

    static func ask() { center?.requestAuthorization(options: [.alert, .sound]) { _, _ in } }

    static func posted(_ p: Post, by who: String) {
        let c = UNMutableNotificationContent()
        c.title = "\(who) is posting “\(p.title)”".capitalizedFirst
        c.body = p.parts.map { "\($0.platform.name)\($0.accountName.map { ", \($0)" } ?? ""): \($0.audience)" }.joined(separator: "\n")
        center?.add(UNNotificationRequest(identifier: p.id, content: c, trigger: nil))
    }
}
