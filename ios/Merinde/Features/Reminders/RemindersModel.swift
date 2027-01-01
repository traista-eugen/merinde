import Foundation
import Observation

/// The phone's notifications. `SystemNotifications` is the real one; tests use a fake.
protocol NotificationScheduler: Sendable {
    func permission() async -> ReminderPermission
    /// Shows the system's question, once ever.
    func askPermission() async
    /// These, instead of those of the same kinds that are waiting.
    func replace(_ kinds: Set<Reminder.Kind>, with reminders: [Reminder], for user: UUID) async
    /// Takes those of a kind that show away, but for these ids.
    func clear(_ kind: Reminder.Kind, except ids: Set<String>) async
    /// One more, or instead of the one with the same id.
    func add(_ reminder: Reminder, for user: UUID) async
    /// The food in the waiting reminder with this id.
    func waitingFoods(_ id: String) async -> [ReminderFood]
    /// Those that are waiting and those that show.
    func removeAll() async
}

/// What someone did with a reminder on the lock screen.
enum ReminderAction: Sendable {
    case open, plan, cook, snooze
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
        /// The recipe of a planned meal.
        case meal(PlannedMeal.ID)
        /// "Start cooking" on it.
        case cook(PlannedMeal.ID)
        /// What is on the stove.
        case cooking
    }

    private(set) var settings = ReminderSettings()
    private(set) var permission = ReminderPermission.notAsked
    /// Of the alarms for timers. Nil before iOS 26, which has none.
    private(set) var alarmPermission: ReminderPermission?
    /// The timers that iOS took no alarm for, as when there are too many. Then only a notification can tell.
    private(set) var refusedAlarms: Set<String> = []
    /// Every timer is heard with the app closed.
    var ringsTimers: Bool { permission == .allowed || (alarmPermission == .allowed && refusedAlarms.isEmpty) }
    /// This one is. Else the app rings itself, as long as it is open.
    func rings(_ timer: String) -> Bool { permission == .allowed || (alarmPermission == .allowed && !refusedAlarms.contains(timer)) }
    /// Set by a tap until the tabs have gone there, which may be after the app has started.
    var opened: Destination?

    @ObservationIgnored private let scheduler: any NotificationScheduler
    @ObservationIgnored private let alarms: any TimerAlarms
    @ObservationIgnored private let store: UserDefaults
    @ObservationIgnored private var user: UUID?
    /// Nil until the pantry has loaded, so nothing is unscheduled because of a slow connection.
    @ObservationIgnored private var items: [PantryItem]?
    /// Days with meals in the plan. Nil until the plan has loaded: no nudge about what isn't known.
    @ObservationIgnored private var plannedDays: Set<Day>?
    /// The dishes with a start time. Nil until the plan, the recipes and the usual times are known.
    @ObservationIgnored private var meals: [MealToStart]?
    /// Of cooking mode. Nil until it is known what is being cooked, so none goes because the app has just started.
    @ObservationIgnored private var timers: [CookingTimer]?
    /// One at a time, so an older plan never lands on top of a newer one.
    @ObservationIgnored private var scheduling: Task<Void, Never>?

    private static let snoozeKey = "reminders.snoozedTo"
    /// Until when starts were put off, by meal.
    private static let putOffKey = "reminders.putOff"
    /// Which starts at night have a reminder the evening before, by meal: they get no second one.
    private static let toldKey = "reminders.told"
    /// Which starts had a reminder, by dish: another dish of the meal gets none then.
    private static let announcedKey = "reminders.announced"
    /// Whose reminders this phone shows, known before anything has loaded.
    private static let userKey = "reminders.user"

    init(scheduler: any NotificationScheduler, alarms: any TimerAlarms = NoAlarms(), store: UserDefaults = .standard) {
        self.scheduler = scheduler
        self.alarms = alarms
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
    func refresh(now: Date = Date()) async {
        await readPermissions()
        await reschedule()
        await rescheduleStarts(now: now)
        await rescheduleTimers(now: now)
    }

    private func readPermissions() async {
        permission = await scheduler.permission()
        alarmPermission = await alarms.permission()
    }

    func pantryChanged(_ items: [PantryItem]) async {
        self.items = items
        await reschedule()
    }

    func planChanged(_ days: Set<Day>) async {
        plannedDays = days
        await reschedule()
    }

    func startsChanged(_ meals: [MealToStart], now: Date = Date()) async {
        self.meals = meals
        await rescheduleStarts(now: now)
    }

    /// Whatever the member chose for the other reminders: someone started these just now.
    func timersChanged(_ timers: [CookingTimer], now: Date = Date()) async {
        self.timers = timers
        await rescheduleTimers(now: now)
    }

    /// After a button outside the app, for which iOS may have started it unseen: nothing has loaded, and it is still the same
    /// person's phone.
    func timersChangedUnseen(_ timers: [CookingTimer], now: Date = Date()) async {
        if user == nil { user = store.string(forKey: Self.userKey).flatMap(UUID.init) }
        await readPermissions()
        await timersChanged(timers, now: now)
    }

    /// With the first timer, on an iOS that has alarms. Afterwards `ringsTimers` says whether anything will ring.
    func askForAlarms() async {
        if alarmPermission == nil { await readPermissions() }
        guard alarmPermission == .notAsked else { return }
        await alarms.askPermission()
        await refresh()
    }

    func change(_ edit: (inout ReminderSettings) -> Void) async {
        let before = settings
        edit(&settings)
        if let user { store.set(try? JSONEncoder().encode(settings), forKey: key(user)) }
        if settings.isOn || settings.nudges || (settings.starts && !before.starts) { await askIfNeeded() }
        await reschedule()
        await rescheduleStarts()
    }

    /// Asks once there is something to be reminded of, not when the app opens.
    func askIfNeeded() async {
        guard permission == .notAsked else { return }
        await scheduler.askPermission()
        await refresh()
    }

    /// Someone has just picked a time for a meal that this phone would tell about.
    func timePicked() async {
        if settings.starts { await askIfNeeded() }
    }

    /// The plan shows starts that this phone won't tell about, though nobody turned that off here.
    var missesStarts: Bool { settings.starts && permission != .allowed }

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
    func respond(_ action: ReminderAction, to reminder: Reminder, for user: UUID?, now: Date = Date()) async {
        guard let user, store.string(forKey: Self.userKey) == user.uuidString else { return }
        if reminder.kind == .start { return await respondToStart(action, reminder, for: user, now: now) }
        if reminder.kind == .timer { return opened = .cooking }
        let today = Day(now)
        switch action {
        case .open: opened = reminder.kind == .expiry ? .useSoon : .plan([])
        // What has expired since is nothing to cook with.
        case .plan: opened = .plan(reminder.foods.filter { $0.expiresOn >= today }.map(\.name))
        case .snooze: await snooze(reminder, for: user, today: today)
        case .cook: break
        }
    }

    private func respondToStart(_ action: ReminderAction, _ reminder: Reminder, for user: UUID, now: Date) async {
        guard let meal = reminder.meal else { return }
        guard action == .snooze else { return opened = action == .cook ? .cook(meal) : .meal(meal) }
        let later = now.addingTimeInterval(Double(StartReminders.putOffBy) * 60)
        var putOff = putOff.filter { $0.value > now }
        putOff[meal] = later
        keep(putOff, Self.putOffKey)
        // With the plan at hand it is worked out anew: the meal may be cooked by now.
        if meals != nil { return await rescheduleStarts(now: now) }
        let again = Reminder(
            kind: .start, day: Day(later), minutes: TimeOfDay(later).minutes, title: reminder.title, body: reminder.body, meal: meal)
        await enqueue { [scheduler] in await scheduler.add(again, for: user) }
    }

    private var putOff: [PlannedMeal.ID: Date] { times(Self.putOffKey) }

    private func keep(_ times: [PlannedMeal.ID: Date], _ key: String) {
        store.set(Dictionary(uniqueKeysWithValues: times.map { ($0.key.uuidString, $0.value) }), forKey: key)
    }

    private func times(_ key: String) -> [PlannedMeal.ID: Date] {
        let stored = store.dictionary(forKey: key) as? [String: Date] ?? [:]
        return stored.reduce(into: [:]) { times, one in if let id = UUID(uuidString: one.key) { times[id] = one.value } }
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
        (user, items, plannedDays, meals, timers, opened, settings) = (nil, nil, nil, nil, nil, nil, ReminderSettings())
        store.removeObject(forKey: Self.putOffKey)
        store.removeObject(forKey: Self.toldKey)
        store.removeObject(forKey: Self.announcedKey)
        store.removeObject(forKey: Self.snoozeKey)
        store.removeObject(forKey: Self.userKey)
        await enqueue { [scheduler, alarms] in
            await scheduler.removeAll()
            _ = await alarms.replace(with: [], ended: [])
            await self.alarmsSet(left: [])
        }
    }

    private func reschedule() async {
        guard let user, let items else { return }
        let snoozed = store.string(forKey: Self.snoozeKey).flatMap(Day.init)
        let reminders = permission == .allowed
            ? ReminderPlan.make(items, settings: settings, snoozedTo: snoozed, plannedDays: plannedDays) : []
        await enqueue { [scheduler] in await scheduler.replace(Reminder.Kind.pantry, with: reminders, for: user) }
    }

    private func rescheduleStarts(now: Date = Date()) async {
        guard let user, let dishes = meals else { return }
        var told = times(Self.toldKey)
        let announced = times(Self.announcedKey)
        let meals = StartReminders.oneForEachMeal(dishes, announced: announced, now: now)
        let reminders = permission == .allowed && settings.starts ? StartReminders.make(meals, putOff: putOff, told: told, now: now) : []
        told = StartReminders.told(reminders, meals, before: told, now: now)
        keep(told, Self.toldKey)
        keep(StartReminders.announced(reminders, meals, told: told, before: announced, now: now), Self.announcedKey)
        let current = StartReminders.current(meals, told: told, now: now)
        await enqueue { [scheduler] in
            await scheduler.replace([.start], with: reminders, for: user)
            await scheduler.clear(.start, except: current)
        }
    }

    private func rescheduleTimers(now: Date) async {
        guard let user, let timers else { return }
        let running = CookingTimer.running(timers, now: now), hasAlarms = alarmPermission == .allowed, notifies = permission == .allowed
        // What has ended and isn't done stays on the Lock Screen, and rings on.
        let ended = timers.filter { $0.endsAt <= now.addingTimeInterval(1) }
        await enqueue { [scheduler, alarms] in
            // An alarm takes the notification's place: both would ring.
            let left = hasAlarms ? await alarms.replace(with: running, ended: ended) : running
            await self.alarmsSet(left: hasAlarms ? left : [])
            await scheduler.replace([.timer], with: notifies ? left.map(\.reminder) : [], for: user)
            await scheduler.clear(.timer, except: Set(ended.map { Reminder.timerID($0.id) }))
        }
    }

    private func alarmsSet(left: [CookingTimer]) { refusedAlarms = Set(left.map(\.id)) }

    private func enqueue(_ work: @escaping @Sendable () async -> Void) async {
        let task = Task { [previous = scheduling] in
            await previous?.value
            await work()
        }
        scheduling = task
        await task.value
    }
}
