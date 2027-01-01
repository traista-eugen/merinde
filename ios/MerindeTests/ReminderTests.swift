import XCTest
@testable import Merinde

final class ReminderPlanTests: XCTestCase {
    private let calendar = Calendar.current
    private let today = Day("2026-10-28")!

    /// Noon today.
    private var now: Date { today.date }

    private func food(_ name: String, _ day: Int?, _ amount: PantryAmount = .quantity(1, .pc)) -> PantryItem {
        PantryItem(id: UUID(), name: name, amount: amount, expiresOn: day.map { today.adding(days: $0) }, isEstimated: false)
    }

    private func plan(_ items: [PantryItem], _ settings: ReminderSettings = ReminderSettings(), snoozedTo: Day? = nil, planned: Set<Day>? = nil, at date: Date? = nil) -> [Reminder] {
        ReminderPlan.make(items, settings: settings, snoozedTo: snoozedTo, plannedDays: planned, now: date ?? now, calendar: calendar)
    }

    func testRemindsTheDayBeforeAndListsWhatExpiresNext() {
        let reminders = plan([food("Mărar", 2), food("Spanac", 1), food("Orez", 100), food("Sare", nil)])
        XCTAssertEqual(reminders.map(\.day), [today, today.adding(days: 1)])
        XCTAssertEqual(reminders[0].foods.map(\.name), ["Spanac", "Mărar"])
        XCTAssertEqual(reminders[1].foods.map(\.name), ["Spanac", "Mărar"])
        XCTAssertEqual(reminders[0].minutes, 18 * 60)
        XCTAssertTrue(reminders[0].body.contains(": spanac. "), reminders[0].body)
    }

    func testTwoDaysBeforeAndOff() {
        var settings = ReminderSettings()
        settings.daysBefore = 2
        XCTAssertEqual(plan([food("Spanac", 3)], settings).map(\.day), [today.adding(days: 1)])
        settings.isOn = false
        XCTAssertTrue(plan([food("Spanac", 3)], settings).isEmpty)
    }

    func testNotForFoodThatIsGoneOrATimeThatHasPassed() {
        XCTAssertTrue(plan([food("Unt", 1, .quantity(0, .g)), food("Boia", 1, .level(.out)), food("Iaurt", -1)]).isEmpty)
        let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: now)!
        XCTAssertTrue(plan([food("Spanac", 1)], at: evening).isEmpty)
    }

    func testSnoozedRemindsAgainTomorrowWhileTheFoodIsThere() {
        let tomorrow = today.adding(days: 1)
        XCTAssertEqual(plan([food("Spanac", 1)], snoozedTo: tomorrow).map(\.day), [today, tomorrow])
        XCTAssertTrue(plan([food("Spanac", 1, .level(.out))], snoozedTo: tomorrow).isEmpty)
    }

    func testNudgesWhenThePlanIsKnownAndHasNothingForTomorrow() {
        XCTAssertTrue(plan([]).isEmpty)
        let nudges = plan([], planned: [today.adding(days: 1)])
        XCTAssertEqual(nudges.first?.day, today.adding(days: 1))
        XCTAssertEqual(nudges.count, ReminderPlan.horizon - 1)
        XCTAssertLessThanOrEqual(plan((0..<30).map { (day: Int) in food("F\(day)", day) }, planned: []).count, 64)
        var settings = ReminderSettings()
        settings.nudges = false
        XCTAssertTrue(plan([], settings, planned: []).isEmpty)
    }

    @MainActor
    func testUseSoonListsWhatExpiresNextThenWhatHasExpired() {
        let items = [food("Iaurt", -1), food("Pui", 2), food("Spanac", 1), food("Orez", 3), food("Unt", 1, .level(.out)), food("Sare", nil)]
        XCTAssertEqual(UseSoonView.items(in: items, today: today).map(\.name), ["Spanac", "Pui", "Iaurt"])
    }

    func testAFoodInTwoPacksIsNamedOnce() {
        let reminders = plan([food("Ouă", 1), food("Ouă", 1), food("Mărar", 2), food("ouă", 2)])
        XCTAssertEqual(reminders[0].foods.map(\.name), ["Ouă", "Mărar"])
        XCTAssertEqual(reminders[0].foods.map(\.expiresOn), [today.adding(days: 1), today.adding(days: 2)])
        let product = UUID()
        let packs = ["Lapte Zuzu", "Lapte Napolact"].map {
            PantryItem(id: UUID(), productID: product, name: $0, amount: .quantity(1, .l), expiresOn: today, isEstimated: false)
        }
        XCTAssertEqual(packs.oncePerFood().map(\.name), ["Lapte Napolact"])
        // Each pack still has its own day before.
        XCTAssertEqual(reminders.count, 2)
    }

    func testTheTextGroupsByDayWithoutAVerb() {
        let text = ReminderText.expiry(
            [ReminderFood(name: "Ouă", expiresOn: today), ReminderFood(name: "Lapte", expiresOn: today), ReminderFood(name: "Mărar", expiresOn: today.adding(days: 2))],
            on: today)
        XCTAssertTrue(text.body.contains(": ouă, lapte. \(today.adding(days: 2).weekdayName): mărar. "), text.body)
    }

    func testLongListsAreCut() {
        let text = ReminderText.expiry((1...5).map { ReminderFood(name: "Food\($0)", expiresOn: today) }, on: today)
        XCTAssertTrue(text.title.contains("food3"))
        XCTAssertFalse(text.title.contains("food4"))
        XCTAssertTrue(text.title.contains("2"))
    }
}

final class FakeScheduler: NotificationScheduler, @unchecked Sendable {
    var current = ReminderPermission.allowed
    private(set) var asked = 0
    private(set) var scheduled: [[Reminder]] = []

    func permission() async -> ReminderPermission { current }
    func askPermission() async {
        asked += 1
        current = .allowed
    }
    private(set) var removedAll = 0
    private(set) var users: [UUID] = []
    func replace(_ kinds: Set<Reminder.Kind>, with reminders: [Reminder], for user: UUID) async {
        scheduled.append((scheduled.last ?? []).filter { !kinds.contains($0.kind) } + reminders)
        users.append(user)
    }
    /// The ids that could stay on the Lock Screen.
    private(set) var kept: [Set<String>] = []
    func clear(_ kind: Reminder.Kind, except ids: Set<String>) async { if kind == .start { kept.append(ids) } else { keptTimers.append(ids) } }
    private(set) var keptTimers: [Set<String>] = []
    func add(_ reminder: Reminder, for user: UUID) async {
        scheduled.append((scheduled.last ?? []).filter { $0.id != reminder.id } + [reminder])
        users.append(user)
    }
    func waitingFoods(_ id: String) async -> [ReminderFood] { scheduled.last?.first { $0.id == id }?.foods ?? [] }
    func removeAll() async {
        removedAll += 1
        scheduled.append([])
    }
}

@MainActor
final class RemindersModelTests: XCTestCase {
    private let fake = FakeScheduler()
    private let suite = "reminder-tests"
    private lazy var store = UserDefaults(suiteName: suite)!
    private lazy var model = RemindersModel(scheduler: fake, store: store)
    private let user = UUID()
    private var spinach: PantryItem {
        PantryItem(id: UUID(), name: "Spanac", amount: .quantity(1, .pc), expiresOn: Day().adding(days: 5), isEstimated: false)
    }

    override func tearDown() { UserDefaults().removePersistentDomain(forName: suite) }

    func testFollowsThePantryAndWaitsUntilItIsKnown() async {
        await model.start(for: user)
        XCTAssertTrue(fake.scheduled.isEmpty)
        await model.pantryChanged([spinach])
        XCTAssertEqual(fake.scheduled.last?.count, 1)
        await model.pantryChanged([])
        XCTAssertEqual(fake.scheduled.last?.count, 0)
    }

    func testEachMemberHasTheirOwnSettings() async {
        await model.start(for: user)
        await model.pantryChanged([spinach])
        await model.change { $0.isOn = false }
        XCTAssertEqual(fake.scheduled.last?.count, 0)
        await model.start(for: UUID())
        XCTAssertTrue(model.settings.isOn)
        await model.start(for: user)
        XCTAssertFalse(model.settings.isOn)
    }

    func testAsksOnceThereIsFoodWithADate() async {
        fake.current = .notAsked
        await model.start(for: user)
        await model.pantryChanged([])
        await model.foodAdded([])
        XCTAssertEqual(fake.asked, 0)
        XCTAssertEqual(fake.scheduled.last?.count, 0)
        // Before `pantryChanged` has told about it.
        await model.foodAdded([spinach])
        await model.foodAdded([spinach])
        XCTAssertEqual(fake.asked, 1)
        XCTAssertEqual(fake.scheduled.last?.count, 1)
    }

    func testSigningOutRemovesThem() async {
        await model.start(for: user)
        await model.pantryChanged([spinach])
        await model.reset()
        XCTAssertEqual(fake.scheduled.last?.count, 0)
        await model.refresh()
        XCTAssertEqual(fake.scheduled.last?.count, 0)
    }

    func testShownRemindersGoOnSignOut() async {
        await model.start(for: user)
        await model.reset()
        XCTAssertEqual(fake.removedAll, 1)
    }

    private func reminder(_ foods: [(String, Int)]) -> Reminder {
        .expiry(foods.map { ReminderFood(name: $0.0, expiresOn: Day().adding(days: $0.1)) }, on: Day(), minutes: 700)
    }

    func testRemindMeTomorrowBeforeThePantryIsKnown() async {
        // The day before, someone was signed in; now the action has started the app.
        await model.start(for: user)
        let again = RemindersModel(scheduler: fake, store: store)
        await again.respond(.snooze, to: reminder([("Spanac", 1), ("Iaurt", 0)]), for: user)
        XCTAssertEqual(fake.scheduled.last?.map(\.day), [Day().adding(days: 1)])
        XCTAssertEqual(fake.scheduled.last?[0].minutes, 700)
        XCTAssertEqual(fake.scheduled.last?[0].foods.map(\.name), ["Spanac"])
        XCTAssertEqual(fake.users.last, user)
        let before = fake.scheduled.count
        await again.respond(.snooze, to: reminder([("Iaurt", 0)]), for: user)
        XCTAssertEqual(fake.scheduled.count, before, "Nothing is left of it tomorrow")
    }

    func testRemindMeTomorrowKeepsWhatTomorrowsSaysAlready() async {
        await model.start(for: user)
        let tomorrow = Day().adding(days: 1)
        await fake.add(.expiry([
            ReminderFood(name: "Spanac", expiresOn: tomorrow), ReminderFood(name: "Pui", expiresOn: tomorrow.adding(days: 2)),
        ], on: tomorrow, minutes: 700), for: user)
        await model.respond(.snooze, to: reminder([("Spanac", 1)]), for: user)
        XCTAssertEqual(fake.scheduled.last?.count, 1)
        XCTAssertEqual(fake.scheduled.last?[0].foods.map(\.name), ["Spanac", "Pui"])
    }

    func testRemindMeTomorrowWithThePantryAtHandIsWorkedOutAnew() async {
        await model.start(for: user)
        let chicken = PantryItem(id: UUID(), name: "Pui", amount: .quantity(1, .pc), expiresOn: Day().adding(days: 2), isEstimated: false)
        await model.pantryChanged([chicken])
        // The spinach was used since.
        await model.respond(.snooze, to: reminder([("Spanac", 1), ("Pui", 2)]), for: user)
        let tomorrow = fake.scheduled.last?.first { $0.day == Day().adding(days: 1) }
        XCTAssertEqual(tomorrow?.foods.map(\.name), ["Pui"])
    }

    func testAReminderForSomeoneElseDoesNothing() async {
        await model.start(for: user)
        await model.respond(.open, to: reminder([("Spanac", 1)]), for: UUID())
        await model.respond(.open, to: reminder([("Spanac", 1)]), for: nil)
        XCTAssertNil(model.opened)
        await model.reset()
        let before = fake.scheduled.count
        for action in [ReminderAction.open, .plan, .snooze] { await model.respond(action, to: reminder([("Spanac", 1)]), for: user) }
        XCTAssertNil(model.opened)
        XCTAssertEqual(fake.scheduled.count, before)
        XCTAssertNil(store.string(forKey: "reminders.snoozedTo"))
    }

    func testWhereATapLeads() async {
        await model.start(for: user)
        await model.respond(.open, to: reminder([("Spanac", 1)]), for: user)
        XCTAssertEqual(model.opened, .useSoon)
        await model.respond(.plan, to: reminder([("Spanac", 1), ("Iaurt", -1)]), for: user)
        XCTAssertEqual(model.opened, .plan(["Spanac"]))
        await model.respond(.open, to: Reminder(kind: .nudge, day: Day(), minutes: 0, title: "", body: ""), for: user)
        XCTAssertEqual(model.opened, .plan([]))
    }

    func testTheSummaryPromisesNoTimeUntilRemindersCanCome() async {
        fake.current = .notAsked
        await model.start(for: user)
        XCTAssertNotEqual(model.summary, model.settings.summary)
        await model.askIfNeeded()
        XCTAssertEqual(model.summary, model.settings.summary)
        fake.current = .denied
        await model.refresh()
        XCTAssertNotEqual(model.summary, model.settings.summary)
        await model.change { $0.isOn = false }
        XCTAssertEqual(model.summary, model.settings.summary, "Off")
    }

    // MARK: Timers

    private func timer(_ id: String, in seconds: TimeInterval) -> CookingTimer {
        CookingTimer(id: id, cooking: UUID(), step: 0, endsAt: Date().addingTimeInterval(seconds), title: "Time's up: \(id)", body: "Soup", alarmText: "")
    }
    private var timers: [String] { (fake.scheduled.last ?? []).filter { $0.kind == .timer }.map(\.title) }

    func testRunningTimersStayWhenTheOthersAreWorkedOutAgain() async {
        await model.start(for: user)
        await model.pantryChanged([spinach])
        await model.timersChanged([timer("rice", in: 600)])
        XCTAssertEqual(fake.scheduled.last?.count, 2, "And the others stay when a timer starts")
        await fake.replace([.start], with: [Reminder(kind: .start, day: Day(), minutes: 0, title: "Start", body: "")], for: user)
        await model.timersChanged([timer("rice", in: 600), timer("soup", in: 60)])
        XCTAssertEqual(fake.scheduled.last?.filter { $0.kind == .start }.count, 1)
        await model.timersChanged([timer("rice", in: 600)])
        await model.pantryChanged([])
        await model.startsChanged([])
        await model.change { $0 = ReminderSettings(isOn: false, nudges: false, starts: false) }
        XCTAssertEqual(timers, ["Time's up: rice"], "Someone started it just now, whatever the other reminders are set to")
        await model.timersChanged([])
        XCTAssertEqual(timers, [])
    }

    func testTimersWaitUntilItIsKnownWhatIsBeingCooked() async {
        await model.start(for: user)
        await model.timersChanged([timer("rice", in: 600)])
        let again = RemindersModel(scheduler: fake, store: store)
        await again.start(for: user)
        await again.refresh()
        XCTAssertEqual(timers, ["Time's up: rice"], "The app has only just started")
    }

    func testOnlyRunningTimersAndNotTooMany() async {
        await model.start(for: user)
        await model.timersChanged([timer("late", in: -5), timer("b", in: 20), timer("a", in: 10)])
        XCTAssertEqual(timers, ["Time's up: a", "Time's up: b"])
        XCTAssertEqual(fake.keptTimers.last, [Reminder.timerID("late")], "The one that rang can stay on the Lock Screen")
        await model.timersChanged((1...40).map { timer("\($0)", in: Double($0) * 60) })
        XCTAssertEqual(timers.count, CookingTimer.limit)
        XCTAssertEqual(timers.first, "Time's up: 1")
        XCTAssertLessThanOrEqual(ReminderPlan.horizon * 2 + StartReminders.limit + CookingTimer.limit, 64)
        await model.timersChanged([])
        XCTAssertEqual(fake.keptTimers.last, [], "Done: it is gone from the Lock Screen too")
    }

    func testTimersComeOnceTheyAreAllowed() async {
        fake.current = .notAsked
        await model.start(for: user)
        await model.timersChanged([timer("rice", in: 600)])
        XCTAssertEqual(timers, [])
        await model.askIfNeeded()
        XCTAssertEqual(timers, ["Time's up: rice"])
        await model.reset()
        XCTAssertEqual(timers, [])
        await model.refresh()
        XCTAssertEqual(timers, [], "Signed out")
    }

    func testWhatATapOnATimerOrStartCookingDoes() async {
        await model.start(for: user)
        await model.respond(.open, to: Reminder(kind: .timer, day: Day(), minutes: 0, title: "", body: "", timer: "a"), for: user)
        XCTAssertEqual(model.opened, .cooking)
        let meal = UUID()
        await model.respond(.cook, to: Reminder(kind: .start, day: Day(), minutes: 0, title: "", body: "", meal: meal), for: user)
        XCTAssertEqual(model.opened, .cook(meal))
        await model.respond(.cook, to: Reminder(kind: .start, day: Day(), minutes: 0, title: "", body: "", meal: meal), for: UUID())
        XCTAssertEqual(model.opened, .cook(meal))
        await model.respond(.open, to: Reminder(kind: .start, day: Day(), minutes: 0, title: "", body: "", meal: meal), for: user)
        XCTAssertEqual(model.opened, .meal(meal))
    }

    /// To the second, and not before the app says so: the trigger has no fractions.
    func testATimerRingsAtItsMoment() throws {
        let moment = Date(timeIntervalSinceReferenceDate: 800_000_000.4)
        let ring = Reminder(kind: .timer, day: Day(moment), minutes: 0, title: "", body: "", timer: "a", at: moment)
        let when = SystemNotifications.when(ring)
        XCTAssertEqual(try XCTUnwrap(when.date), Date(timeIntervalSinceReferenceDate: 800_000_001))
        XCTAssertEqual(when.timeZone, .gmt, "The night the clocks change too")
        let food = SystemNotifications.when(reminder([("Spanac", 1)]))
        XCTAssertEqual([food.hour, food.minute, food.second], [11, 40, nil])
        XCTAssertNil(food.timeZone, "By the kitchen clock")
    }

    func testTheIdsOfEachKind() {
        let ids = ["timer-a", "start-b", "expiry-2026-01-01", "nudge-2026-01-01"]
        XCTAssertEqual(SystemNotifications.ids(ids, of: [.timer]), ["timer-a"])
        XCTAssertEqual(SystemNotifications.ids(ids, of: Reminder.Kind.pantry), Array(ids.dropFirst(2)))
        let running = Reminder(kind: .timer, day: Day(), minutes: 0, title: "", body: "", timer: "a", at: Date())
        XCTAssertEqual(SystemNotifications.gone(ids + ["timer-old"], of: [.timer], now: [running]), ["timer-old"], "The one that runs on is never away")
    }
}
