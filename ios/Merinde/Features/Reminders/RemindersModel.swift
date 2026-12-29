import Foundation
import Observation

/// The phone's notifications. `SystemNotifications` is the real one; tests use a fake.
protocol NotificationScheduler: Sendable {
    func permission() async -> ReminderPermission
    /// Shows the system's question, once ever.
    func askPermission() async
    /// These, instead of the ones that are waiting.
    func replace(with reminders: [Reminder], for user: UUID) async
    /// One more, or instead of the one with the same id.
    func add(_ reminder: Reminder, for user: UUID) async
    /// The food in the waiting reminder with this id.
    func waitingFoods(_ id: String) async -> [ReminderFood]
    /// Those that are waiting and those that show.
    func removeAll() async
}

/// What someone did with a reminder on the lock screen.
enum ReminderAction: Sendable {
    case open, plan, snooze
}

enum ReminderPermission: Sendable {
    case notAsked, allowed, denied
}

/// Keeps the scheduled reminders in step with the pantry and the member's settings.
@MainActor
@Observable
final class RemindersModel {
    /// Where a tapped notification leads.
    enum Destination: Equatable {
        case useSoon
        /// With the food a reminder was about, or none.
        case plan([String])
    }

    private(set) var settings = ReminderSettings()
    private(set) var permission = ReminderPermission.notAsked
    /// Set by a tap until the tabs have gone there, which may be after the app has started.
    var opened: Destination?

    @ObservationIgnored private let scheduler: any NotificationScheduler
    @ObservationIgnored private let store: UserDefaults
    @ObservationIgnored private var user: UUID?
    /// Nil until the pantry has loaded, so nothing is unscheduled because of a slow connection.
    @ObservationIgnored private var items: [PantryItem]?
    /// Days with meals in the plan. Nil until the plan has loaded: no nudge about what isn't known.
    @ObservationIgnored private var plannedDays: Set<Day>?
    /// One at a time, so an older plan never lands on top of a newer one.
    @ObservationIgnored private var scheduling: Task<Void, Never>?

    private static let snoozeKey = "reminders.snoozedTo"
    /// Whose reminders this phone shows, known before anything has loaded.
    private static let userKey = "reminders.user"

    init(scheduler: any NotificationScheduler, store: UserDefaults = .standard) {
        self.scheduler = scheduler
        self.store = store
    }

    private func key(_ user: UUID) -> String { "reminders.\(user.uuidString)" }

    func start(for user: UUID) async {
        self.user = user
        store.set(user.uuidString, forKey: Self.userKey)
        settings = store.data(forKey: key(user)).flatMap { try? JSONDecoder().decode(ReminderSettings.self, from: $0) } ?? ReminderSettings()
        await refresh()
    }

    /// The permission may have changed in Settings, and days have passed.
    func refresh() async {
        permission = await scheduler.permission()
        await reschedule()
    }

    func pantryChanged(_ items: [PantryItem]) async {
        self.items = items
        await reschedule()
    }

    func planChanged(_ days: Set<Day>) async {
        plannedDays = days
        await reschedule()
    }

    func change(_ edit: (inout ReminderSettings) -> Void) async {
        edit(&settings)
        if let user { store.set(try? JSONEncoder().encode(settings), forKey: key(user)) }
        if settings.isOn || settings.nudges { await askIfNeeded() }
        await reschedule()
    }

    /// Asks once there is something to be reminded of, not when the app opens.
    func askIfNeeded() async {
        guard permission == .notAsked else { return }
        await scheduler.askPermission()
        await refresh()
    }

    /// With the pantry it was added to: `pantryChanged` comes only after the screen has updated.
    func foodAdded(_ items: [PantryItem]) async {
        self.items = items
        guard settings.isOn, items.contains(where: { $0.expiresOn != nil }) else { return }
        await askIfNeeded()
    }

    /// The value in the Household sheet: no time while nothing can come.
    var summary: String {
        guard settings.isOn, permission != .allowed else { return settings.summary }
        return permission == .denied ? String(localized: "Notifications are off") : String(localized: "Not allowed yet")
    }

    /// Nothing happens with a reminder for someone who isn't signed in here any more.
    func respond(_ action: ReminderAction, to reminder: Reminder, for user: UUID?, today: Day = Day()) async {
        guard let user, store.string(forKey: Self.userKey) == user.uuidString else { return }
        switch action {
        case .open: opened = reminder.kind == .expiry ? .useSoon : .plan([])
        // What has expired since is nothing to cook with.
        case .plan: opened = .plan(reminder.foods.filter { $0.expiresOn >= today }.map(\.name))
        case .snooze: await snooze(reminder, for: user, today: today)
        }
    }

    /// "Remind me tomorrow", at the same time.
    private func snooze(_ reminder: Reminder, for user: UUID, today: Day) async {
        let tomorrow = today.adding(days: 1)
        store.set(tomorrow.iso, forKey: Self.snoozeKey)
        // With the pantry at hand, tomorrow's is worked out anew.
        if items != nil { return await refresh() }
        // Else from what it was about, and what tomorrow's says already.
        let left = reminder.foods.filter { $0.expiresOn >= tomorrow }
        guard !left.isEmpty else { return }
        await enqueue { [scheduler] in
            let id = Reminder.expiry(left, on: tomorrow, minutes: reminder.minutes).id
            let foods = left.merged(with: await scheduler.waitingFoods(id))
            await scheduler.add(.expiry(foods, on: tomorrow, minutes: reminder.minutes), for: user)
        }
    }

    /// When the person signs out or leaves the household: nobody must hear about this pantry any more.
    func reset() async {
        (user, items, plannedDays, opened, settings) = (nil, nil, nil, nil, ReminderSettings())
        store.removeObject(forKey: Self.snoozeKey)
        store.removeObject(forKey: Self.userKey)
        await enqueue { [scheduler] in await scheduler.removeAll() }
    }

    private func reschedule() async {
        guard let user, let items else { return }
        let snoozed = store.string(forKey: Self.snoozeKey).flatMap(Day.init)
        let reminders = permission == .allowed
            ? ReminderPlan.make(items, settings: settings, snoozedTo: snoozed, plannedDays: plannedDays) : []
        await enqueue { [scheduler] in await scheduler.replace(with: reminders, for: user) }
    }

    private func enqueue(_ work: @escaping @Sendable () async -> Void) async {
        let task = Task { [previous = scheduling] in
            await previous?.value
            await work()
        }
        scheduling = task
        await task.value
    }
}
