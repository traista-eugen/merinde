import Foundation
import UserNotifications

/// Notifications the phone schedules itself, so they need no push server and no paid Apple account.
struct SystemNotifications: NotificationScheduler {
    static let expiryCategory = "expiry"
    static let startCategory = "start"
    static let snoozeAction = "snooze"
    static let planAction = "plan"
    static let cookAction = "cook"
    private static let foodsKey = "foods"
    private static let userKey = "user"
    private static let kindKey = "kind"
    private static let mealKey = "meal"

    private var center: UNUserNotificationCenter { .current() }

    func permission() async -> ReminderPermission {
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: .notAsked
        case .denied: .denied
        default: .allowed
        }
    }

    func askPermission() async { _ = try? await center.requestAuthorization(options: [.alert, .sound]) }

    func replace(_ kinds: Set<Reminder.Kind>, with reminders: [Reminder], for user: UUID) async {
        // The others stay: a start that was put off doesn't go because someone bought milk.
        let old = await center.pendingNotificationRequests().map(\.identifier)
        // One that is still there is replaced by its new self, so a timer that ends right now isn't lost in between.
        center.removePendingNotificationRequests(withIdentifiers: Self.gone(old, of: kinds, now: reminders))
        for reminder in reminders { await add(reminder, for: user) }
    }

    /// An old one would mislead, and its "In 10 minutes" would take the place of the right one.
    func clear(_ kind: Reminder.Kind, except ids: Set<String>) async {
        let shown = await center.deliveredNotifications().map(\.request.identifier)
        center.removeDeliveredNotifications(withIdentifiers: Self.ids(shown, of: [kind]).filter { !ids.contains($0) })
    }

    /// Those that `Reminder.id` made for these kinds.
    static func ids(_ ids: [String], of kinds: Set<Reminder.Kind>) -> [String] {
        ids.filter { id in kinds.contains { id.hasPrefix("\($0.rawValue)-") } }
    }

    static func gone(_ old: [String], of kinds: Set<Reminder.Kind>, now reminders: [Reminder]) -> [String] {
        let new = Set(reminders.map(\.id))
        return ids(old, of: kinds).filter { !new.contains($0) }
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
        switch reminder.kind {
        case .expiry: content.categoryIdentifier = Self.expiryCategory
        case .start: if !reminder.isEarly { content.categoryIdentifier = Self.startCategory }
        case .nudge, .timer: break
        }
        content.userInfo = [Self.userKey: user.uuidString, Self.kindKey: reminder.kind.rawValue]
        if let meal = reminder.meal { content.userInfo[Self.mealKey] = meal.uuidString }
        if let foods = try? JSONEncoder().encode(reminder.foods) { content.userInfo[Self.foodsKey] = String(decoding: foods, as: UTF8.self) }
        try? await center.add(
            UNNotificationRequest(
                identifier: reminder.id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: Self.when(reminder), repeats: false)))
    }

    /// A timer ends at a moment, wherever the phone is and whatever the clocks do that night. The others follow the kitchen
    /// clock.
    static func when(_ reminder: Reminder) -> DateComponents {
        guard let at = reminder.at else {
            return DateComponents(
                year: reminder.day.year, month: reminder.day.month, day: reminder.day.day, hour: reminder.minutes / 60, minute: reminder.minutes % 60)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        // Not a moment before the app says so too.
        let whole = Date(timeIntervalSinceReferenceDate: at.timeIntervalSinceReferenceDate.rounded(.up))
        return calendar.dateComponents([.calendar, .timeZone, .year, .month, .day, .hour, .minute, .second], from: whole)
    }

    static func user(in content: UNNotificationContent) -> UUID? { (content.userInfo[userKey] as? String).flatMap(UUID.init) }

    static func foods(in content: UNNotificationContent) -> [ReminderFood] {
        guard let text = content.userInfo[foodsKey] as? String else { return [] }
        return (try? JSONDecoder().decode([ReminderFood].self, from: Data(text.utf8))) ?? []
    }

    static func meal(in content: UNNotificationContent) -> PlannedMeal.ID? { (content.userInfo[mealKey] as? String).flatMap(UUID.init) }

    static func kind(of content: UNNotificationContent) -> Reminder.Kind {
        // One without was scheduled by an older app.
        (content.userInfo[kindKey] as? String).flatMap(Reminder.Kind.init) ?? (content.categoryIdentifier == expiryCategory ? .expiry : .nudge)
    }

    static func registerActions() {
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(
                identifier: expiryCategory,
                actions: [
                    UNNotificationAction(identifier: planAction, title: String(localized: "Plan a meal"), options: .foreground),
                    UNNotificationAction(identifier: snoozeAction, title: String(localized: "Remind me tomorrow")),
                ],
                intentIdentifiers: []),
            UNNotificationCategory(
                identifier: startCategory,
                actions: [
                    UNNotificationAction(identifier: cookAction, title: String(localized: "Start cooking"), options: .foreground),
                    UNNotificationAction(identifier: snoozeAction, title: String(localized: "In 10 minutes")),
                ],
                intentIdentifiers: []),
        ])
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    /// While the app is open too: each comes only once. Cooking mode says on the screen itself which timer has ended.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        SystemNotifications.kind(of: notification.request.content) == .timer ? [.sound] : [.banner, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let content = response.notification.request.content
        let actions: [String: ReminderAction] = [
            UNNotificationDefaultActionIdentifier: .open, SystemNotifications.planAction: .plan, SystemNotifications.cookAction: .cook,
            SystemNotifications.snoozeAction: .snooze,
        ]
        guard let action = actions[response.actionIdentifier] else { return }
        let time = (response.notification.request.trigger as? UNCalendarNotificationTrigger)?.dateComponents
        let reminder = Reminder(
            kind: SystemNotifications.kind(of: content), day: Day(),
            minutes: (time?.hour ?? 18) * 60 + (time?.minute ?? 0), title: content.title, body: content.body,
            foods: SystemNotifications.foods(in: content), meal: SystemNotifications.meal(in: content))
        await reminders.respond(action, to: reminder, for: SystemNotifications.user(in: content))
    }
}
