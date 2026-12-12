import Foundation
import UserNotifications

/// UNUserNotificationCenter crashes without a bundle, so every entry point
/// is a no-op unless we're a packaged .app.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let chargeID = "dev.magicapple.MagicApple.charge"
    static let memoryID = "dev.magicapple.MagicApple.memory"
    static let memoryCategory = "dev.magicapple.MagicApple.memory.cat"
    static let actionSnooze = "snooze"
    static let actionTonight = "tonight"
    static let actionDetails = "details"

    /// Routed notification actions: (actionIdentifier, categoryId).
    var onAction: ((String, String) -> Void)?

    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil
    }

    func requestAuth() {
        center?.delegate = self
        center?.requestAuthorization(options: [.alert]) { _, _ in }
        let cat = UNNotificationCategory(
            identifier: Self.memoryCategory,
            actions: [
                UNNotificationAction(identifier: Self.actionSnooze, title: "Nhắc sau"),
                UNNotificationAction(identifier: Self.actionTonight, title: "Hẹn restart tối nay"),
                UNNotificationAction(identifier: Self.actionDetails, title: "Xem chi tiết"),
            ],
            intentIdentifiers: [])
        center?.setNotificationCategories([cat])
    }

    /// Same identifier per call site — the system replaces, not piles up.
    func post(id: String, title: String, body: String, category: String? = nil) {
        guard let center else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        if let category { c.categoryIdentifier = category }
        center.add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .list] }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        onAction?(response.actionIdentifier,
                  response.notification.request.content.categoryIdentifier)
    }
}
