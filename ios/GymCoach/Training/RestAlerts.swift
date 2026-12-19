import Foundation
import UserNotifications

@MainActor
protocol RestAlerts: AnyObject {
    func restStarted(endsAt: Date, title: String, body: String)
    func restCancelled()
}

/// A local notification at the end of rest, for when the phone is locked or
/// another app is open. Only one rest is ever pending.
@MainActor
final class NotificationRestAlerts: RestAlerts {
    nonisolated private static let identifier = "rest"
    private var asked = false

    func restStarted(endsAt: Date, title: String, body: String) {
        if !asked {
            asked = true
            Self.requestPermission()
        }
        Self.schedule(after: max(1, endsAt.timeIntervalSinceNow), title: title, body: body)
    }

    func restCancelled() {
        Self.cancel()
    }

    private nonisolated static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private nonisolated static func schedule(after seconds: TimeInterval, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)) { _ in }
    }

    private nonisolated static func cancel() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }
}
