import AppKit
import UserNotifications

/// macOS notifications for new review requests. Clicking one opens the pull request.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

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

    func notifyReviewRequested(_ pr: PullRequest) {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = "Review requested"
        content.subtitle = "\(pr.repo)#\(pr.number)"
        content.body = pr.title
        content.sound = .default
        content.userInfo = ["url": pr.url]
        center.add(UNNotificationRequest(identifier: pr.url, content: content, trigger: nil))
    }

    // Show the banner even when FolderTerm is the active app.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        if let s = response.notification.request.content.userInfo["url"] as? String, let url = URL(string: s) {
            NSWorkspace.shared.open(url)
        }
        completionHandler()
    }
}
