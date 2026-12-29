import Foundation
import UserNotifications

/// Notifications the phone schedules itself, so they need no push server and no paid Apple account.
struct SystemNotifications: NotificationScheduler {
    static let expiryCategory = "expiry"
    static let snoozeAction = "snooze"
    static let planAction = "plan"
    private static let foodsKey = "foods"
    private static let userKey = "user"

    private var center: UNUserNotificationCenter { .current() }

    func permission() async -> ReminderPermission {
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: .notAsked
        case .denied: .denied
        default: .allowed
        }
    }

    func askPermission() async { _ = try? await center.requestAuthorization(options: [.alert, .sound]) }

    func replace(with reminders: [Reminder], for user: UUID) async {
        center.removeAllPendingNotificationRequests()
        for reminder in reminders { await add(reminder, for: user) }
    }

    func removeAll() async {
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }

    func waitingFoods(_ id: String) async -> [ReminderFood] {
        await center.pendingNotificationRequests().first { $0.identifier == id }.map { Self.foods(in: $0.content) } ?? []
    }

    func add(_ reminder: Reminder, for user: UUID) async {
        let content = UNMutableNotificationContent()
        content.title = reminder.title
        content.body = reminder.body
        content.sound = .default
        content.threadIdentifier = reminder.kind.rawValue
        if reminder.kind == .expiry { content.categoryIdentifier = Self.expiryCategory }
        content.userInfo = [Self.userKey: user.uuidString]
        if let foods = try? JSONEncoder().encode(reminder.foods) { content.userInfo[Self.foodsKey] = String(decoding: foods, as: UTF8.self) }
        let when = DateComponents(
            year: reminder.day.year, month: reminder.day.month, day: reminder.day.day, hour: reminder.minutes / 60, minute: reminder.minutes % 60)
        try? await center.add(
            UNNotificationRequest(identifier: reminder.id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false)))
    }

    static func user(in content: UNNotificationContent) -> UUID? { (content.userInfo[userKey] as? String).flatMap(UUID.init) }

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
        let actions: [String: ReminderAction] = [
            UNNotificationDefaultActionIdentifier: .open, SystemNotifications.planAction: .plan, SystemNotifications.snoozeAction: .snooze,
        ]
        guard let action = actions[response.actionIdentifier] else { return }
        let time = (response.notification.request.trigger as? UNCalendarNotificationTrigger)?.dateComponents
        let reminder = Reminder(
            kind: content.categoryIdentifier == SystemNotifications.expiryCategory ? .expiry : .nudge, day: Day(),
            minutes: (time?.hour ?? 18) * 60 + (time?.minute ?? 0), title: content.title, body: content.body,
            foods: SystemNotifications.foods(in: content))
        await reminders.respond(action, to: reminder, for: SystemNotifications.user(in: content))
    }
}
