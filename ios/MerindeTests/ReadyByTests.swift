import XCTest
@testable import Merinde

/// When to start cooking.
final class CookingStartTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Bucharest")!
        return calendar
    }()
    private let friday = Day("2026-10-30")!

    private func at(_ day: Day, _ time: String) -> Date { TimeOfDay(time)!.on(day, calendar: calendar) }
    private func start(_ ready: String, _ day: Day? = nil, takes minutes: Int, timed: Bool = true) -> CookingStart {
        CookingStart(TimeOfDay(ready)!, on: day ?? friday, .taking(minutes, timed: timed), calendar: calendar)
    }
    private func clock(_ start: CookingStart) -> String { "\(Day(start.start, calendar: calendar).iso) \(TimeOfDay(start.start, calendar: calendar).text)" }

    func testTimesOfDay() {
        XCTAssertEqual(TimeOfDay("07:05")?.minutes, 425)
        XCTAssertEqual(TimeOfDay("19:00:00")?.text, "19:00")
        for bad in ["", "19", "24:00", "12:60", "a:b", "-1:00"] { XCTAssertNil(TimeOfDay(bad), bad) }
        XCTAssertEqual(ReadyTime.usual.time(usual: TimeOfDay(minutes: 60)), TimeOfDay(minutes: 60))
        XCTAssertNil(ReadyTime.usual.time(usual: nil))
        XCTAssertNil(ReadyTime.never.time(usual: TimeOfDay(minutes: 60)))
        XCTAssertEqual(ReadyTime.at(TimeOfDay(minutes: 30)).time(usual: TimeOfDay(minutes: 60)), TimeOfDay(minutes: 30))
    }

    func testCountsBackWithTenMinutesToSpare() {
        XCTAssertEqual(clock(start("19:00", takes: 100)), "2026-10-30 17:10")
        XCTAssertFalse(start("19:00", takes: 100).isAbout)
        XCTAssertTrue(start("19:00", takes: 100, timed: false).isAbout)
    }

    func testAroundMidnight() {
        XCTAssertEqual(clock(start("00:30", takes: 60)), "2026-10-29 23:20")
        XCTAssertEqual(clock(start("00:10", takes: 0)), "2026-10-30 00:00")
        XCTAssertEqual(clock(start("13:00", takes: 24 * 60)), "2026-10-29 12:50", "A marinade")
        XCTAssertEqual(clock(start("08:00", Day("2027-01-01")!, takes: 600)), "2026-12-31 21:50")
    }

    /// The cooking takes its real minutes, whatever the clock on the wall does meanwhile.
    func testTheNightTheClocksChange() {
        let spring = Day("2027-03-28")!, autumn = Day("2027-10-31")!
        XCTAssertEqual(clock(start("08:00", spring, takes: 350)), "2027-03-28 01:00", "3:00 became 4:00")
        XCTAssertEqual(clock(start("08:00", autumn, takes: 350)), "2027-10-31 03:00", "4:00 became 3:00")
        XCTAssertEqual(start("08:00", autumn, takes: 350).ready.timeIntervalSince(start("08:00", autumn, takes: 350).start), 6 * 3600)
        XCTAssertEqual(clock(start("12:00", spring, takes: 60)), "2027-03-28 10:50")
        // A time that isn't there that night is an hour later, and not another day.
        XCTAssertEqual(Day(start("03:30", spring, takes: 0).ready, calendar: calendar), spring)
        // The evening before is still at 20:00.
        XCTAssertEqual(start("08:00", spring, takes: 350).eveningBefore(calendar: calendar), at(Day("2027-03-27")!, "20:00"))
    }

    func testTooLate() {
        let start = start("19:00", takes: 100)
        XCTAssertFalse(start.isTooLate(at: at(friday, "17:10")))
        XCTAssertFalse(start.isTooLate(at: at(friday, "17:10").addingTimeInterval(59)))
        let late = at(friday, "17:11")
        XCTAssertTrue(start.isTooLate(at: late))
        XCTAssertEqual(start.readyIfStarted(at: late), at(friday, "19:01"), "Never before the time that is too soon")
        XCTAssertNil(start.reminder(after: late, calendar: calendar))
        XCTAssertNil(start.reminder(after: start.start, calendar: calendar))
    }

    func testAStartAtNightIsToldTheEveningBefore() {
        let thursday = friday.adding(days: -1), noon = at(thursday, "12:00")
        func reminder(_ start: CookingStart, _ now: Date) -> String {
            start.reminder(after: now, calendar: calendar).map { "\($0.at == at(thursday, "20:00") ? "evening" : TimeOfDay($0.at, calendar: calendar).text) \($0.isEarly)" } ?? "none"
        }
        XCTAssertEqual(reminder(start("08:00", takes: 100), noon), "evening true", "6:10")
        XCTAssertEqual(reminder(start("00:30", takes: 60), noon), "evening true", "23:20 the same evening")
        XCTAssertEqual(reminder(start("08:00", takes: 50), noon), "07:00 false", "Not at night any more")
        XCTAssertEqual(reminder(start("08:00", takes: 590), noon), "evening true", "22:00")
        XCTAssertEqual(reminder(start("08:00", takes: 591), noon), "21:59 false")
        // The evening has passed.
        XCTAssertEqual(reminder(start("08:00", takes: 100), at(thursday, "20:00")), "06:10 false")
        XCTAssertEqual(reminder(start("08:00", takes: 100), at(friday, "06:10")), "none")
    }

    func testTheTexts() {
        let day = Day().adding(days: 3), version = RecipeVersion.taking(100)
        let evening = TimeOfDay(minutes: 19 * 60)
        let start = CookingStart(evening, on: day, version)
        XCTAssertEqual(ReadyByText.row(start, on: day), "Start \(TimeOfDay(minutes: 17 * 60 + 10).shown) · ready \(evening.shown)")
        XCTAssertEqual(ReadyByText.sentence(start, on: day), "Start at \(TimeOfDay(minutes: 17 * 60 + 10).shown)")
        XCTAssertNil(ReadyByText.night(start))
        let long = CookingStart(evening, on: day, .taking(24 * 60 - 10, timed: false)), before = day.adding(days: -1)
        XCTAssertTrue(ReadyByText.row(long, on: day).hasPrefix("Start about \(before.date.formatted(.dateTime.weekday(.abbreviated)))"), ReadyByText.row(long, on: day))
        XCTAssertTrue(ReadyByText.sentence(long, on: day).contains(before.date.formatted(.dateTime.weekday(.wide))))
        XCTAssertTrue(ReadyByText.night(CookingStart(TimeOfDay(minutes: 480), on: day, version))!.hasSuffix("the evening before."))
        XCTAssertTrue(ReadyByText.night(CookingStart(TimeOfDay(minutes: 30), on: day, version))!.hasSuffix("that evening."))
        XCTAssertEqual(ReadyByText.duration(version), "It takes 1 h 40 min; you work for 25 min of it. Plus 10 minutes to spare.")
        // Ready only tomorrow.
        let now = TimeOfDay(minutes: 23 * 60).on(Day())
        let tomorrow = Day().adding(days: 1).date.formatted(.dateTime.weekday(.wide))
        XCTAssertTrue(ReadyByText.startingNow(CookingStart(evening, on: Day(), version), now: now).contains(tomorrow))
    }
}

extension RecipeVersion {
    static func taking(_ minutes: Int, timed: Bool = true, first: String? = nil) -> RecipeVersion {
        var version = FakeRecipeService.recipe("Pie").variants[0].current
        let content = version.content
        version = RecipeVersion(
            id: UUID(), number: 1, content: RecipeContent(servings: content.servings, totalMinutes: minutes, ingredients: content.ingredients, steps: content.steps),
            createdBy: nil, createdAt: Date())
        if timed { version.times = RecipeTimes(totalMinutes: minutes, handsOnMinutes: 25, steps: [.init(name: first, minutes: max(minutes, 1), handsOff: false, during: nil)]) }
        return version
    }
}

/// The times of the plan's meals, and what this phone reminds of.
@MainActor
final class MealTimingTests: XCTestCase {
    private let fake = FakePlanService(), fakeRecipes = FakeRecipeService(), scheduler = FakeScheduler()
    private let suite = "ready-by-tests"
    private lazy var store = UserDefaults(suiteName: suite)!
    private lazy var plan = PlanModel(service: fake, store: store)
    private lazy var recipes = RecipesModel(service: fakeRecipes)
    private lazy var reminders = RemindersModel(scheduler: scheduler, store: store)
    private let ana = UUID(), mihai = UUID()
    private let tomorrow = Day().adding(days: 1)
    private lazy var dinner = MealPlace(day: tomorrow, meal: .dinner)
    private var roast = FakeRecipeService.recipe("Roast")
    private let seven = TimeOfDay(minutes: 19 * 60)
    private lazy var home = HouseholdInfo(
        id: UUID(), name: "P", members: [ana, mihai].map { HouseholdMember(userID: $0, displayName: nil, role: .member) }, currentUserID: ana,
        mealTimes: [.dinner: seven])

    override func tearDown() { UserDefaults().removePersistentDomain(forName: suite) }

    override func setUp() async throws {
        roast.variants[0].current = .taking(100, first: "Season")
        fakeRecipes.saved = [roast]
        fake.put(MealSlot(dinner), roast.variants[0].id, MealTiming(cook: ana))
        await recipes.load()
        await plan.load()
        await reminders.start(for: ana)
    }

    private var meal: PlannedMeal { plan.meals[0] }
    private var starts: [Reminder] { (scheduler.scheduled.last ?? []).filter { $0.kind == .start } }

    private func tell() async { await reminders.startsChanged(plan.toStart(recipes, in: home)) }

    func testTheUsualTimeCountsUntilTheMealHasItsOwn() async {
        await tell()
        XCTAssertEqual(starts.map(\.minutes), [17 * 60 + 10])
        XCTAssertEqual(starts[0].day, tomorrow)
        XCTAssertEqual(starts[0].title, "Time to start: Roast")
        XCTAssertEqual(starts[0].body, "Ready by \(seven.shown). First: Season.")
        XCTAssertEqual(starts[0].meal, meal.id)
        let isSaved = await plan.setTiming(TimingChange(ready: .at(TimeOfDay(minutes: 20 * 60))), meal.id)
        XCTAssertTrue(isSaved)
        await tell()
        XCTAssertEqual(starts.map(\.minutes), [18 * 60 + 10], "Moved, not one more")
        _ = await plan.setTiming(TimingChange(ready: .never), meal.id)
        await tell()
        XCTAssertTrue(starts.isEmpty)
        _ = await plan.setTiming(TimingChange(ready: .usual), meal.id)
        home.mealTimes = [:]
        await tell()
        XCTAssertTrue(starts.isEmpty, "No usual time")
    }

    func testOnlyTheCooksPhone() async {
        _ = await plan.setTiming(TimingChange(cook: mihai), meal.id)
        await tell()
        XCTAssertTrue(starts.isEmpty)
        XCTAssertEqual(meal.timing.ready, .usual)
        // Who was to cook left: everyone's phone tells, also before the server has said so.
        plan.gone = { [mihai] in [mihai] }
        XCTAssertNil(plan.cook(of: meal))
        await tell()
        XCTAssertEqual(starts.count, 1)
    }

    func testGoesWithTheMealAndMovesWithTheRecipe() async throws {
        await tell()
        XCTAssertEqual(starts.count, 1)
        try await plan.setCooked(true, meal.id)
        await tell()
        XCTAssertTrue(starts.isEmpty, "Cooked")
        try await plan.setCooked(false, meal.id)
        roast.variants[0].current = .taking(40)
        fakeRecipes.saved = [roast]
        await recipes.load()
        await tell()
        XCTAssertEqual(starts.map(\.minutes), [18 * 60 + 10])
        XCTAssertEqual(starts[0].body, "Ready by \(seven.shown).", "The step has no name")
        _ = await plan.remove(plan.meals)
        await tell()
        XCTAssertTrue(starts.isEmpty, "Removed")
    }

    func testAnotherRecipeAndUndoKeepTheTimeAndTheCook() async {
        let timing = MealTiming(ready: .at(TimeOfDay(minutes: 1200)), cook: mihai)
        _ = await plan.setTiming(TimingChange(ready: timing.ready, cook: timing.cook), meal.id)
        _ = await plan.set([MealChoice(slot: plan.slot(replacing: meal), variantID: UUID(), servings: 2)])
        XCTAssertNil(fake.choices.last?[0].timing, "The server carries it over")
        XCTAssertEqual(meal.timing, timing)
        let before = plan.meals
        _ = await plan.remove(before)
        _ = await plan.putBack(before)
        XCTAssertEqual(fake.choices.last?[0].timing, timing)
        XCTAssertEqual(meal.timing, timing)
    }

    func testAChangeThatIsntSavedGoesBack() async {
        fake.saveError = URLError(.notConnectedToInternet)
        fake.whileWaiting = { @MainActor [plan] in XCTAssertEqual(plan.meals[0].timing.ready, .never, "Shows at once") }
        let isSaved = await plan.setTiming(TimingChange(ready: .never), meal.id)
        XCTAssertFalse(isSaved)
        XCTAssertEqual(meal.timing, MealTiming(cook: ana))
        fake.whileWaiting = nil
        let isGone = await plan.setTiming(TimingChange(ready: .never), UUID())
        XCTAssertFalse(isGone, "Someone picked another recipe meanwhile")
    }

    /// A refresh that began before must not bring the old time back.
    func testAnOlderAnswerDoesntUndoATime() async {
        fake.whileLoading = { @MainActor [plan] in _ = await plan.setTiming(TimingChange(ready: .never), plan.meals[0].id) }
        await plan.load()
        XCTAssertEqual(meal.timing.ready, .never)
    }

    func testAStartAtNight() async {
        _ = await plan.setTiming(TimingChange(ready: .at(TimeOfDay(minutes: 8 * 60))), meal.id)
        let noon = Day().date
        let early = StartReminders.make(plan.toStart(recipes, in: home), now: noon)
        XCTAssertEqual(early.map(\.day), [Day()])
        XCTAssertEqual(early.map(\.minutes), [20 * 60])
        XCTAssertEqual(early[0].title, "Start at \(TimeOfDay(minutes: 6 * 60 + 10).shown) tomorrow: Roast")
        XCTAssertTrue(early[0].isEarly)
        // 23:50 the evening before.
        roast.variants[0].current = .taking(8 * 60)
        fakeRecipes.saved = [roast]
        await recipes.load()
        let tonight = StartReminders.make(plan.toStart(recipes, in: home), now: noon)
        XCTAssertEqual(tonight.map(\.title), ["Start at \(TimeOfDay(minutes: 23 * 60 + 50).shown) tonight: Roast"])
        let late = StartReminders.make(plan.toStart(recipes, in: home), now: TimeOfDay(minutes: 21 * 60).on(Day()))
        XCTAssertEqual(late.map(\.title), ["Time to start: Roast"])
        XCTAssertEqual(late.map(\.minutes), [23 * 60 + 50])
    }

    func testInTenMinutes() async {
        let start = TimeOfDay(minutes: 17 * 60 + 10).on(tomorrow), now = start.addingTimeInterval(120)
        let meals = plan.toStart(recipes, in: home)
        let later = now.addingTimeInterval(600)
        XCTAssertTrue(StartReminders.make(meals, now: now).isEmpty)
        XCTAssertEqual(StartReminders.make(meals, putOff: [meal.id: later], now: now).map(\.minutes), [17 * 60 + 22])
        XCTAssertTrue(StartReminders.make(meals, putOff: [meal.id: later], now: later).isEmpty, "Only once more")
        // Moved to later since: the new start counts.
        _ = await plan.setTiming(TimingChange(ready: .at(TimeOfDay(minutes: 1200))), meal.id)
        XCTAssertEqual(StartReminders.make(plan.toStart(recipes, in: home), putOff: [meal.id: later], now: now).map(\.minutes), [18 * 60 + 10])
    }

    func testAStartPutOffStaysWhenThePantryChanges() async {
        // The action has started the app: nothing is loaded yet.
        let again = RemindersModel(scheduler: scheduler, store: store)
        let now = Date()
        await again.respond(.snooze, to: Reminder(kind: .start, day: Day(), minutes: 0, title: "T", body: "B", meal: meal.id), for: ana, now: now)
        XCTAssertEqual(starts.map(\.minutes), [TimeOfDay(now.addingTimeInterval(600)).minutes])
        XCTAssertEqual(starts.map(\.title), ["T"])
        await reminders.pantryChanged([PantryItem(id: UUID(), name: "Lapte", amount: .quantity(1, .l), expiresOn: tomorrow.adding(days: 3), isEstimated: false)])
        XCTAssertEqual(starts.count, 1)
        XCTAssertTrue(scheduler.scheduled.last!.contains { $0.kind == .expiry })
        await tell()
        XCTAssertTrue(scheduler.scheduled.last!.contains { $0.kind == .expiry }, "And the other way round")
        XCTAssertEqual(starts.map(\.day), [tomorrow], "The meal is only tomorrow")
    }

    func testATapOpensTheMeal() async {
        await reminders.respond(.open, to: Reminder(kind: .start, day: Day(), minutes: 0, title: "", body: "", meal: meal.id), for: ana)
        XCTAssertEqual(reminders.opened, .meal(meal.id))
    }

    func testOffOnThisPhoneOrNotAllowed() async {
        await tell()
        XCTAssertFalse(reminders.missesStarts)
        await reminders.change { $0.starts = false }
        XCTAssertTrue(starts.isEmpty)
        XCTAssertFalse(reminders.missesStarts, "They turned it off")
        await reminders.change { $0.starts = true }
        XCTAssertEqual(starts.count, 1)
        scheduler.current = .denied
        await reminders.refresh()
        XCTAssertTrue(starts.isEmpty)
        XCTAssertTrue(reminders.missesStarts)
        await reminders.timePicked()
        XCTAssertEqual(scheduler.asked, 0, "They said no once")
        scheduler.current = .notAsked
        await reminders.refresh()
        await reminders.timePicked()
        XCTAssertEqual(scheduler.asked, 1)
        XCTAssertEqual(starts.count, 1)
    }

    /// iOS keeps 64, and drops the rest without a word.
    func testAFullPlanStaysWithinTheLimit() {
        let start = plan.toStart(recipes, in: home)[0].start
        let many = (0..<80).map { _ in MealToStart(meal: UUID(), title: "Soup", first: nil, start: start) }
        XCTAssertEqual(StartReminders.make(many).count, StartReminders.limit)
        XCTAssertLessThan(StartReminders.limit + 2 * ReminderPlan.horizon, 64)
        XCTAssertEqual(Set(StartReminders.make(many).map(\.id)).count, StartReminders.limit)
    }

    func testSettingsFromBeforeThereWereStarts() throws {
        let old = try JSONDecoder().decode(ReminderSettings.self, from: Data(#"{"isOn":false,"daysBefore":2,"minutes":600,"nudges":false,"nudgeMinutes":700}"#.utf8))
        XCTAssertEqual(old, ReminderSettings(isOn: false, daysBefore: 2, minutes: 600, nudges: false, nudgeMinutes: 700, starts: true))
    }

    func testAHouseholdFromBeforeThereWereMealTimes() throws {
        let old = try JSONDecoder().decode(HouseholdInfo.self, from: Data(#"{"id":"\#(ana)","name":"P","members":[],"currentUserID":"\#(ana)"}"#.utf8))
        XCTAssertEqual(old.mealTimes, [:])
        XCTAssertEqual(try JSONDecoder().decode(HouseholdInfo.self, from: JSONEncoder().encode(home)), home)
    }

    // MARK: Usual times

    private func household() async -> (HouseholdModel, FakeHouseholdService) {
        let fake = FakeHouseholdService()
        fake.household = home
        let model = HouseholdModel(service: fake)
        await model.load()
        return (model, fake)
    }

    func testTheUsualTimesAreSavedOneByOneTheLatestLast() async {
        let (model, fake) = await household()
        let first = Task { await model.setMealTime(TimeOfDay(minutes: 780), for: .lunch) }
        fake.whileWaiting = { @MainActor in
            guard fake.savedTimes.count == 1 else { return }
            await model.setMealTime(TimeOfDay(minutes: 800), for: .lunch)
            await model.setMealTime(nil, for: .dinner)
        }
        await first.value
        XCTAssertEqual(fake.savedTimes, [[.lunch: TimeOfDay(minutes: 780)], [.lunch: TimeOfDay(minutes: 800), .dinner: nil]])
        XCTAssertEqual(model.household?.mealTimes, [.lunch: TimeOfDay(minutes: 800)])
        XCTAssertNil(model.errorMessage)
    }

    func testAUsualTimeThatIsntSavedGoesBack() async {
        let (model, fake) = await household()
        fake.timesError = URLError(.timedOut)
        await model.setMealTime(nil, for: .dinner)
        XCTAssertEqual(model.household?.mealTimes, [.dinner: seven])
        XCTAssertNotNil(model.errorMessage)
        // An answer from before a change doesn't undo it.
        fake.timesError = nil
        fake.whileWaiting = { @MainActor in
            fake.whileWaiting = nil
            await model.setMealTime(TimeOfDay(minutes: 480), for: .breakfast)
        }
        await model.load()
        XCTAssertEqual(model.household?.mealTimes, [.dinner: seven, .breakfast: TimeOfDay(minutes: 480)])
    }
}
