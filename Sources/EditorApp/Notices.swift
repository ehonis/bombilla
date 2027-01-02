import Foundation
import Posting
import UserNotifications

/// Tells the person on the Mac when an agent posts something, whatever they are doing, and when an
/// export is through while they are in another app.
@MainActor enum Notices {
    private final class Clicks: NSObject, UNUserNotificationCenterDelegate {
        let open: @MainActor (String, [String: String]) -> Void
        init(_ open: @escaping @MainActor (String, [String: String]) -> Void) { self.open = open }

        nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }

        nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
            let n = r.notification.request, about = n.content.userInfo as? [String: String] ?? [:]
            await open(n.identifier, about)
        }
    }

    private static var clicks: Clicks?
    /// Run from the build folder there is no app to notify for, and asking for the center ends the process.
    private static var center: UNUserNotificationCenter? { Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil }

    static func start(open: @escaping @MainActor (_ id: String, _ about: [String: String]) -> Void) {
        clicks = Clicks(open)
        center?.delegate = clicks
    }

    #if DEBUG
    /// With pretended platforms nothing leaves the app: a test never asks the Mac for permission.
    private static let pretends = ProcessInfo.processInfo.environment["BOMBILLA_FAKE_PLATFORMS"] != nil
    private(set) static var asked = 0
    private(set) static var said: [UNNotificationRequest] = []
    /// A click on a notice, as the Mac reports it.
    static func click(_ r: UNNotificationRequest) { clicks?.open(r.identifier, r.content.userInfo as? [String: String] ?? [:]) }
    private static func stands(_ r: UNNotificationRequest?) -> Bool {
        if pretends { if let r { said.append(r) } else { asked += 1 } }
        return pretends
    }
    #else
    private static func stands(_ r: UNNotificationRequest?) -> Bool { false }
    #endif

    static func ask() {
        if stands(nil) { return }
        center?.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private static func send(_ c: UNMutableNotificationContent, _ id: String) {
        let r = UNNotificationRequest(identifier: id, content: c, trigger: nil)
        if !stands(r) { center?.add(r) }
    }

    /// Tells what a click on a notice is about: an export, else the post of that id.
    static let exportMark = "export "

    /// An export is through, or stopped with an error, while the person was elsewhere.
    static func exported(_ title: String, _ body: String, id: String, about: [String: String]) {
        let c = UNMutableNotificationContent()
        (c.title, c.body, c.userInfo) = (title, body, about)
        send(c, exportMark + id)
    }

    static func posted(_ p: Post, by who: String) {
        let c = UNMutableNotificationContent()
        c.title = "\(who) is posting “\(p.title)”".capitalizedFirst
        c.body = p.parts.map { "\($0.platform.name)\($0.accountName.map { ", \($0)" } ?? ""): \($0.audience)" }.joined(separator: "\n")
        send(c, p.id)
    }
}
