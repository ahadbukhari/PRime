import AppKit
import UserNotifications

enum NotificationManager {
    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// A mention or review request from the inbox.
    static func notify(_ item: InboxNotification) {
        let what = switch item.reason {
        case "review_requested": "Review requested"
        case "team_mention": "Your team was mentioned"
        default: "You were mentioned"
        }
        notify(title: "\(what) in \(item.repo)",
               body: item.number.map { "#\($0): \(item.title)" } ?? item.title,
               target: .thread(item))
    }

    static func notify(newPullRequest pr: WorkItem, in filter: PRFilter) {
        notify(title: "New pull request in \(pr.repo)", body: "#\(pr.number): \(pr.title)",
               target: .pullRequest(repo: pr.repo, number: pr.number, filter: filter))
    }

    private static func notify(title: String, body: String, target: AlertTarget) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = target.userInfo
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        )
    }
}

/// Receives clicks on PRime's alerts. A click can be what starts the app, so it is held until
/// something is there to act on it.
final class AlertClicks: NSObject, UNUserNotificationCenterDelegate {
    static let shared = AlertClicks()

    private struct Click {
        /// Nil for an alert that doesn't say what it is about, such as one from an older version.
        let target: AlertTarget?
    }

    private var pending: Click?

    var handler: ((AlertTarget?) -> Void)? {
        didSet { deliver() }
    }

    func receive(_ target: AlertTarget?) {
        pending = Click(target: target)
        deliver()
    }

    private func deliver() {
        guard let handler, let click = pending else { return }
        pending = nil
        handler(click.target)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            let target = AlertTarget(userInfo: response.notification.request.content.userInfo)
            Task { @MainActor in AlertClicks.shared.receive(target) }
        }
        completionHandler()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Set this early, or a click that launched the app is lost.
        UNUserNotificationCenter.current().delegate = AlertClicks.shared
    }

    func applicationWillTerminate(_ notification: Notification) {
        SnapshotCache.flush()
    }
}
