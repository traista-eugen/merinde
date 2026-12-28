import Foundation
import Observation

/// The phone's notifications. `SystemNotifications` is the real one; tests use a fake.
protocol NotificationScheduler: Sendable {
    func permission() async -> ReminderPermission
    /// Shows the system's question, once ever.
    func askPermission() async
    /// These, instead of the ones that are waiting.
    func replace(with reminders: [Reminder]) async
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

    init(scheduler: any NotificationScheduler, store: UserDefaults = .standard) {
        self.scheduler = scheduler
        self.store = store
    }

    private func key(_ user: UUID) -> String { "reminders.\(user.uuidString)" }

    func start(for user: UUID) async {
        self.user = user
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

    func foodAdded() async {
        guard settings.isOn, items?.contains(where: { $0.expiresOn != nil }) == true else { return }
        await askIfNeeded()
    }

    /// "Remind me tomorrow", at the same time. May run before anyone's pantry and settings have loaded, so what
    /// it was about comes with it.
    func snooze(_ foods: [ReminderFood], minutes: Int, today: Day = Day()) async -> Reminder? {
        let tomorrow = today.adding(days: 1)
        store.set(tomorrow.iso, forKey: Self.snoozeKey)
        let left = foods.filter { $0.expiresOn >= tomorrow }
        if items != nil { await reschedule() }
        return left.isEmpty ? nil : .expiry(left, on: tomorrow, minutes: minutes)
    }

    /// When the person signs out: the next one must not hear about this pantry.
    func reset() async {
        (user, items, plannedDays, opened, settings) = (nil, nil, nil, nil, ReminderSettings())
        store.removeObject(forKey: Self.snoozeKey)
        await schedule([])
    }

    private func reschedule() async {
        guard user != nil, let items else { return }
        let snoozed = store.string(forKey: Self.snoozeKey).flatMap(Day.init)
        await schedule(
            permission == .allowed ? ReminderPlan.make(items, settings: settings, snoozedTo: snoozed, plannedDays: plannedDays) : [])
    }

    private func schedule(_ reminders: [Reminder]) async {
        let task = Task { [previous = scheduling, scheduler] in
            await previous?.value
            await scheduler.replace(with: reminders)
        }
        scheduling = task
        await task.value
    }
}
