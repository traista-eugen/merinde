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
        XCTAssertTrue(reminders[0].body.hasPrefix("Spanac"))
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
    func replace(with reminders: [Reminder]) async { scheduled.append(reminders) }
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
        await model.foodAdded()
        XCTAssertEqual(fake.asked, 0)
        await model.pantryChanged([spinach])
        XCTAssertEqual(fake.scheduled.last?.count, 0)
        await model.foodAdded()
        await model.foodAdded()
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

    func testRemindMeTomorrowSaysItForTomorrow() async {
        let today = Day()
        let again = await model.snooze(
            [ReminderFood(name: "Spanac", expiresOn: today.adding(days: 1)), ReminderFood(name: "Iaurt", expiresOn: today)], minutes: 700, today: today)
        XCTAssertEqual(again?.minutes, 700)
        XCTAssertEqual(again?.day, today.adding(days: 1))
        XCTAssertEqual(again?.foods.map(\.name), ["Spanac"])
        let none = await model.snooze([ReminderFood(name: "Iaurt", expiresOn: today)], minutes: 700, today: today)
        XCTAssertNil(none)
    }
}
