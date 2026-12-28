import Foundation
import UserNotifications

/// Notifications the phone schedules itself, so they need no push server and no paid Apple account.
struct SystemNotifications: NotificationScheduler {
    static let expiryCategory = "expiry"
    static let snoozeAction = "snooze"
    static let planAction = "plan"
    private static let foodsKey = "foods"

    private var center: UNUserNotificationCenter { .current() }

    func permission() async -> ReminderPermission {
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: .notAsked
        case .denied: .denied
        default: .allowed
        }
    }

    func askPermission() async { _ = try? await center.requestAuthorization(options: [.alert, .sound]) }

    func replace(with reminders: [Reminder]) async {
        center.removeAllPendingNotificationRequests()
        for reminder in reminders { await add(reminder) }
    }

    func add(_ reminder: Reminder) async {
        let content = UNMutableNotificationContent()
        content.title = reminder.title
        content.body = reminder.body
        content.sound = .default
        content.threadIdentifier = reminder.kind.rawValue
        if reminder.kind == .expiry { content.categoryIdentifier = Self.expiryCategory }
        if let foods = try? JSONEncoder().encode(reminder.foods) { content.userInfo = [Self.foodsKey: String(decoding: foods, as: UTF8.self)] }
        let when = DateComponents(
            year: reminder.day.year, month: reminder.day.month, day: reminder.day.day, hour: reminder.minutes / 60, minute: reminder.minutes % 60)
        try? await center.add(
            UNNotificationRequest(identifier: reminder.id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false)))
    }

    static func foods(in content: UNNotificationContent) -> [ReminderFood] {
        guard let text = content.userInfo[foodsKey] as? String else { return [] }
        return (try? JSONDecoder().decode([ReminderFood].self, from: Data(text.utf8))) ?? []
    }

    static func registerActions() {
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(
                identifier: expiryCategory,
                actions: [
                    UNNotificationAction(identifier: planAction, title: String(localized: "Plan a meal"), options: .foreground),
                    UNNotificationAction(identifier: snoozeAction, title: String(localized: "Remind me tomorrow")),
                ],
                intentIdentifiers: [])
        ])
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    /// While the app is open too: the reminder comes once a day.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions { [.banner, .sound] }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let content = response.notification.request.content
        if response.actionIdentifier == SystemNotifications.snoozeAction {
            let time = (response.notification.request.trigger as? UNCalendarNotificationTrigger)?.dateComponents
            let minutes = (time?.hour ?? 18) * 60 + (time?.minute ?? 0)
            if let again = await reminders.snooze(SystemNotifications.foods(in: content), minutes: minutes) {
                await SystemNotifications().add(again)
            }
        } else if response.actionIdentifier == SystemNotifications.planAction {
            // What has expired since is nothing to cook with.
            reminders.opened = .plan(SystemNotifications.foods(in: content).filter { $0.expiresOn >= Day() }.map(\.name))
        } else if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            reminders.opened = content.categoryIdentifier == SystemNotifications.expiryCategory ? .useSoon : .plan([])
        }
    }
}
