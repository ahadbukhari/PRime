import Foundation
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
               body: item.number.map { "#\($0): \(item.title)" } ?? item.title)
    }

    static func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        )
    }
}
