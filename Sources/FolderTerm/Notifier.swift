import AppKit
import UserNotifications

/// macOS notifications. What a click does is in the notification's userInfo:
/// "url" opens a web page; anything else goes to `onClick` (e.g. "tab" to show a tab).
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    /// Handles clicks that aren't a plain URL.
    var onClick: (([String: String]) -> Void)?

    private var center: UNUserNotificationCenter? {
        // UNUserNotificationCenter crashes in a binary that isn't inside an app bundle (e.g. `swift run`).
        Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
    }

    func start() {
        center?.delegate = self
    }

    /// Asks macOS for permission the first time; later calls return the saved answer.
    func requestPermission() {
        center?.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// `id` replaces an earlier notification with the same id instead of stacking.
    func post(id: String, title: String, subtitle: String = "", body: String = "", info: [String: String] = [:]) {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = subtitle
        content.body = body
        content.sound = .default
        content.userInfo = info
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    func notifyReviewRequested(_ pr: PullRequest) {
        post(id: "review:" + pr.url, title: "Review requested", subtitle: "\(pr.repo)#\(pr.number)",
             body: pr.title, info: ["url": pr.url])
    }

    // Show the banner even when FolderTerm is the active app.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        var info: [String: String] = [:]
        for (k, v) in response.notification.request.content.userInfo {
            if let k = k as? String, let v = v as? String { info[k] = v }
        }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if let s = info["url"], let url = URL(string: s) {
                    NSWorkspace.shared.open(url)
                } else {
                    Notifier.shared.onClick?(info)
                }
            }
        }
        completionHandler()
    }
}
