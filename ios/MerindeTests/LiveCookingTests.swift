import XCTest
@testable import Merinde

/// Times counted in minutes from when cooking began, a whole minute.
private let start = Date(timeIntervalSinceReferenceDate: 800_000_000 - 800_000_000.truncatingRemainder(dividingBy: 60))
private func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

/// 0 Season, 1 Roast (hands-off, cook through), 2 Eggs alongside it (hands-off too), 3 Rest (hands-off).
private func chicken(_ owner: CookingModel.Owner = .init(user: UUID(), household: UUID()), title: String = "Chicken", name: String? = nil, begun: Date = start) -> Cooking {
    func step(_ minutes: Int, _ own: String, free: Bool = false, during: Int? = nil, cookThrough: Bool = false) -> RecipeTimes.Step {
        RecipeTimes.Step(name: name ?? own, minutes: minutes, handsOff: free, during: during, uses: [], cookThrough: cookThrough)
    }
    return Cooking(
        user: owner.user, household: owner.household, recipe: UUID(), variant: UUID(), version: UUID(), title: title,
        content: RecipeContent(servings: 4, totalMinutes: 100, ingredients: [], steps: ["Season it.", "Roast it.", "Boil the eggs.", "Let it rest."]),
        times: RecipeTimes(totalMinutes: 100, handsOnMinutes: 25, steps: [
            step(10, "Season"), step(80, "Roast", free: true, cookThrough: true), step(15, "Eggs", free: true, during: 2), step(10, "Rest", free: true),
        ]), servings: 4, readyBy: nil, now: begun)
}

@MainActor
final class FakeActivities: CookingActivities {
    var shown: [ShownActivity] = []
    /// What iOS says when they are turned off.
    var refuses = false
    var areAllowed = true
    var phoneStarted: Date?
    private(set) var started: [CookingActivity] = []
    private(set) var updates = 0
    private(set) var ended: [String] = []

    func start(_ activity: CookingActivity, _ state: CookingActivity.ContentState) -> Bool {
        guard !refuses else { return false }
        started.append(activity)
        shown.append(ShownActivity(id: "\(started.count)", cooking: activity.cooking, isOver: false, state: state))
        return true
    }
    func update(_ id: String, _ state: CookingActivity.ContentState) async {
        updates += 1
        // iOS takes its time, for the first one the longest: another change can come meanwhile.
        if updates == 1 { try? await Task.sleep(for: .milliseconds(100)) }
        shown = shown.map { $0.id == id ? ShownActivity(id: id, cooking: $0.cooking, isOver: $0.isOver, state: state) : $0 }
    }
    func end(_ id: String) async {
        ended.append(id)
        shown.removeAll { $0.id == id }
    }
}

final class FakeAlarms: TimerAlarms, @unchecked Sendable {
    var current: ReminderPermission?
    /// What the person taps.
    var answer = ReminderPermission.allowed
    /// Steps that iOS takes no alarm for.
    var fails: Set<Int> = []
    private(set) var asked = 0
    private(set) var set: [CookingTimer] = []
    private(set) var ringing: [CookingTimer] = []

    init(_ current: ReminderPermission?) { self.current = current }

    func permission() async -> ReminderPermission? { current }
    func askPermission() async {
        asked += 1
        current = answer
    }
    func replace(with timers: [CookingTimer], ended: [CookingTimer]) async -> [CookingTimer] {
        (set, ringing) = (timers.filter { !fails.contains($0.step) }, ended)
        return timers.filter { fails.contains($0.step) }
    }
}

// MARK: What it says

final class CookingActivityTests: XCTestCase {
    private func state(_ cooking: Cooking, _ minutes: Double) -> CookingActivity.ContentState { .init(cooking, at: at(minutes)) }

    func testWithoutATimerTheOpenStep() {
        let now = state(chicken(), 0)
        XCTAssertEqual(now.timers, [])
        XCTAssertNil(now.staleAt)
        XCTAssertEqual(now.step, 0)
        XCTAssertEqual(now.place, String(localized: "Step \(1) of \(4)"))
        XCTAssertEqual(now.shortPlace, String(localized: "step \(1)/\(4)"))
        XCTAssertEqual(now.name, "Season")
        XCTAssertNotNil(now.ready)
        XCTAssertNil(now.meanwhile)
        XCTAssertNil(now.open)
    }

    /// One tap mustn't finish a roast that isn't in the oven.
    func testNoDoneForAStepWhoseTimerHasntBeenStarted() {
        var cooking = chicken()
        cooking.finish(0, at: at(10))
        var now = state(cooking, 10)
        XCTAssertNil(now.step)
        XCTAssertNotNil(now.open)
        XCTAssertEqual(now.name, "Roast")
        cooking.startTimer(1, at: at(10))
        now = state(cooking, 10)
        XCTAssertNil(now.open)
        XCTAssertEqual(now.timers.map(\.step), [1])
    }

    func testARunningTimerAndWhatToDoMeanwhile() throws {
        var cooking = chicken()
        cooking.finish(0, at: at(10))
        cooking.startTimer(1, at: at(10))
        let now = state(cooking, 20), roast = try XCTUnwrap(now.timers.first)
        XCTAssertEqual(now.timers.count, 1)
        XCTAssertEqual(roast.name, "Roast")
        XCTAssertEqual(roast.step, 1)
        XCTAssertEqual(roast.startedAt, at(10))
        XCTAssertEqual(roast.endsAt, at(90))
        XCTAssertEqual(now.staleAt, at(90))
        XCTAssertEqual(now.meanwhile, String(localized: "Meanwhile: \("Eggs")"))
        XCTAssertNotNil(roast.check, "Meat")
        XCTAssertTrue(roast.addMinute.contains("Roast"), "VoiceOver says for which timer")
        XCTAssertTrue(roast.done.contains("Roast"))
    }

    func testTheNextTwoAndNothingMeanwhileThatRunsAlready() {
        var cooking = chicken()
        cooking.finish(0, at: at(10))
        cooking.startTimer(1, at: at(10))
        cooking.open(2, at: at(20))
        cooking.startTimer(2, at: at(20))
        let now = state(cooking, 21)
        XCTAssertEqual(now.timers.map(\.name), ["Eggs", "Roast"])
        XCTAssertEqual(now.staleAt, at(35))
        XCTAssertNil(now.meanwhile)
        XCTAssertNil(now.timers.first?.check)
    }

    /// What waits for an answer comes first, and iOS draws again when the other one ends.
    func testAnEndedOneComesFirst() throws {
        var cooking = chicken()
        cooking.finish(0, at: at(10))
        cooking.startTimer(1, at: at(10))
        cooking.open(2, at: at(20))
        cooking.startTimer(2, at: at(20))
        let now = state(cooking, 40)
        XCTAssertEqual(now.timers.map(\.name), ["Eggs", "Roast"])
        XCTAssertEqual(now.staleAt, at(90))
        let first = try XCTUnwrap(now.timers.first), last = try XCTUnwrap(now.timers.last)
        XCTAssertTrue(now.hasEnded(first, at: at(40), isStale: false))
        XCTAssertFalse(now.hasEnded(last, at: at(40), isStale: false))
        XCTAssertNil(state(cooking, 95).staleAt)
    }

    /// iOS may draw a moment before the clock says so, with the app closed: nothing would correct it.
    func testOutOfDateMeansThatTheNextOneHasEnded() throws {
        var cooking = chicken()
        cooking.finish(0, at: at(10))
        cooking.startTimer(1, at: at(10))
        cooking.open(2, at: at(20))
        cooking.startTimer(2, at: at(20))
        let now = state(cooking, 21), early = at(35).addingTimeInterval(-0.5)
        let first = try XCTUnwrap(now.timers.first), last = try XCTUnwrap(now.timers.last)
        XCTAssertFalse(now.hasEnded(first, at: early, isStale: false))
        XCTAssertTrue(now.hasEnded(first, at: early, isStale: true))
        XCTAssertFalse(now.hasEnded(last, at: early, isStale: true), "The other one still runs")
    }

    func testAllStepsDone() {
        var cooking = chicken()
        for (step, minute) in [(0, 10.0), (1, 90), (2, 95), (3, 100)] {
            cooking.open(step, at: at(minute - 1))
            cooking.finish(step, at: at(minute))
        }
        XCTAssertTrue(cooking.isFinished)
        let now = state(cooking, 101)
        XCTAssertNil(now.step, "Nothing for Done to finish")
        XCTAssertNil(now.name)
        XCTAssertNil(now.open)
        XCTAssertNil(now.ready, "It is ready")
        XCTAssertNotNil(state(chicken(), 0).ready)
        XCTAssertEqual(now.place, String(localized: "All steps are done"))
        XCTAssertEqual(now.timers, [])
    }

    /// iOS refuses more than 4 KB, both parts together.
    func testLongNamesFit() throws {
        let long = String(repeating: "ț", count: 80)
        var cooking = chicken(title: String(repeating: "ă", count: 200), name: long)
        cooking.finish(0, at: at(10))
        cooking.startTimer(1, at: at(10))
        cooking.open(2, at: at(20))
        cooking.startTimer(2, at: at(20))
        let encoder = JSONEncoder()
        let size = try encoder.encode(CookingActivity(cooking)).count + encoder.encode(state(cooking, 21)).count
        XCTAssertLessThan(size, 4096)
    }

    /// An alarm says all that the notification did, as it is written.
    func testAnAlarmSaysTheRecipeAndToCheckTheMeat() throws {
        var cooking = chicken(title: "Chicken 3.5% @ home")
        cooking.finish(0, at: at(10))
        cooking.startTimer(1, at: at(10))
        cooking.open(2, at: at(20))
        cooking.startTimer(2, at: at(20))
        let roast = try XCTUnwrap(cooking.reminders.first { $0.step == 1 }), eggs = try XCTUnwrap(cooking.reminders.first { $0.step == 2 })
        for timer in [roast, eggs] {
            XCTAssertTrue(timer.alarmText.hasSuffix("\nChicken 3.5% @ home"))
            XCTAssertEqual(String(localized: LocalizedStringResource(stringLiteral: timer.alarmText)), timer.alarmText)
        }
        XCTAssertTrue(roast.alarmText.hasPrefix(CookingText.isCookedThrough("Roast")), "First, so iOS doesn't cut it")
        XCTAssertTrue(eggs.alarmText.hasPrefix(CookingText.ended("Eggs")))
    }

    func testAnAlarmIsTheSameForTheSameStep() {
        let cooking = UUID()
        func timer(_ step: Int, of id: UUID) -> CookingTimer {
            CookingTimer(id: "", cooking: id, step: step, endsAt: start, title: "", body: "", alarmText: "")
        }
        XCTAssertEqual(timer(1, of: cooking).alarmID, timer(1, of: cooking).alarmID)
        XCTAssertEqual(Set((0..<40).map { timer($0, of: cooking).alarmID }).count, 40)
        XCTAssertNotEqual(timer(1, of: cooking).alarmID, timer(1, of: UUID()).alarmID)
    }
}

// MARK: When it is there

@MainActor
final class LiveCookingTests: XCTestCase {
    private let folder = URL.temporaryDirectory.appending(path: "live-\(UUID().uuidString)")
    private let suite = "live-cooking-tests"
    private lazy var defaults = UserDefaults(suiteName: suite)!
    private let me = CookingModel.Owner(user: UUID(), household: UUID())
    private let activities = FakeActivities(), scheduler = FakeScheduler()
    private var alarms = FakeAlarms(nil)
    /// Tomorrow at 8:00, so 12 hours later is the same day, at whatever time the tests run.
    private var now = TimeOfDay(minutes: 8 * 60).on(Day().adding(days: 1))
    private lazy var live = LiveCooking(activities)
    private lazy var kitchen = model()
    private lazy var reminders = RemindersModel(scheduler: scheduler, alarms: alarms, store: defaults)

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    private func model() -> CookingModel { CookingModel(store: PhoneStore(folder: folder), clock: { [unowned self] in now }) }
    private func wait(minutes: Double) { now += minutes * 60 }
    private var state: CookingActivity.ContentState? { activities.shown.first?.state }
    private var notified: [String] { (scheduler.scheduled.last ?? []).filter { $0.kind == .timer }.map(\.title) }

    /// The roast is in the oven and the eggs still to boil.
    private func roast() async {
        kitchen.resume(for: me)
        kitchen.begin(chicken(me, begun: now))
        await reminders.start(for: me.user)
        wait(minutes: 10)
        kitchen.finish(0)
        wait(minutes: 1)
        kitchen.startTimer(1)
        await reminders.timersChanged(kitchen.cooking?.reminders ?? [], now: now)
        await live.show(kitchen)
    }

    func testOneFromStartToEnd() async throws {
        kitchen.resume(for: me)
        await live.show(kitchen)
        XCTAssertTrue(activities.started.isEmpty)
        kitchen.begin(chicken(me, begun: now))
        await live.show(kitchen)
        await live.show(kitchen)
        XCTAssertEqual(activities.started.map(\.title), ["Chicken"])
        XCTAssertEqual(activities.updates, 0, "Nothing has changed")
        wait(minutes: 10)
        kitchen.finish(0)
        await live.show(kitchen)
        XCTAssertEqual(state?.name, "Roast")
        XCTAssertEqual(activities.started.count, 1)
        XCTAssertTrue(kitchen.end(try XCTUnwrap(kitchen.cooking).id))
        await live.show(kitchen)
        XCTAssertEqual(activities.shown, [])
    }

    func testAnotherRecipeTakesItsPlace() async {
        await roast()
        kitchen.begin(chicken(me, title: "Soup", begun: now))
        await live.show(kitchen)
        XCTAssertEqual(activities.shown.map(\.cooking), [kitchen.cooking?.id], "Not before the question is answered")
        kitchen.stopForWanted()
        await live.show(kitchen)
        XCTAssertEqual(activities.started.map(\.title), ["Chicken", "Soup"])
        XCTAssertEqual(activities.shown.map(\.cooking), [kitchen.cooking?.id])
    }

    func testSwipedAwayItStaysAway() async {
        await roast()
        activities.shown = []
        wait(minutes: 5)
        kitchen.addMinute(1)
        await live.show(kitchen)
        XCTAssertEqual(activities.shown, [])
        kitchen = model()
        kitchen.resume(for: me)
        await live.show(kitchen)
        XCTAssertEqual(activities.shown, [], "Also after the app was closed")
    }

    func testAfterEightHoursANewOne() async {
        await roast()
        activities.shown = activities.shown.map { ShownActivity(id: $0.id, cooking: $0.cooking, isOver: true, state: $0.state) }
        wait(minutes: 8 * 60)
        await live.show(kitchen)
        XCTAssertEqual(activities.started.count, 2)
        XCTAssertEqual(activities.ended, ["1"])
        XCTAssertEqual(activities.shown.map(\.isOver), [false])
    }

    /// iOS has taken it off the Lock Screen after 12 hours. Only looking brings none back: it may have been swiped away.
    func testGoneForGoodItComesWithTheNextThingDone() async {
        await roast()
        activities.shown = []
        wait(minutes: 7 * 60)
        kitchen.addMinute(1)
        await live.show(kitchen)
        XCTAssertEqual(activities.shown, [], "iOS would still show it: they swiped it away")
        wait(minutes: 5 * 60)
        XCTAssertNil(kitchen.leftSince)
        await live.show(kitchen)
        XCTAssertEqual(activities.shown, [])
        kitchen.finish(1)
        await live.show(kitchen)
        XCTAssertEqual(activities.shown.count, 1)
    }

    func testAForgottenPotGetsNone() async {
        await roast()
        activities.shown = activities.shown.map { ShownActivity(id: $0.id, cooking: $0.cooking, isOver: true, state: $0.state) }
        for _ in 0..<3 {
            wait(minutes: 24 * 60)
            await live.show(kitchen)
            XCTAssertEqual(activities.shown, [])
        }
        XCTAssertEqual(activities.started.count, 1)
        kitchen.finish(1)
        await live.show(kitchen)
        XCTAssertEqual(activities.shown.count, 1, "It goes on after all")
    }

    func testAfterARestartItComesWithTheNextThingDone() async {
        activities.phoneStarted = now - 3600
        await roast()
        activities.shown = []
        wait(minutes: 10)
        kitchen.addMinute(1)
        await live.show(kitchen)
        XCTAssertEqual(activities.shown, [], "Started before it began: they swiped it away")
        activities.phoneStarted = now + 60
        wait(minutes: 5)
        await live.show(kitchen)
        XCTAssertEqual(activities.shown, [])
        kitchen.addMinute(1)
        await live.show(kitchen)
        XCTAssertEqual(activities.shown.count, 1)
    }

    func testSwitchedOffAndOnItComesBack() async {
        await roast()
        (activities.areAllowed, activities.refuses, activities.shown) = (false, true, [])
        await live.show(kitchen)
        XCTAssertEqual(activities.shown, [])
        (activities.areAllowed, activities.refuses) = (true, false)
        await live.show(kitchen)
        XCTAssertEqual(activities.shown.count, 1)
    }

    func testTurnedOffItComesOnceItIsAllowed() async {
        activities.refuses = true
        await roast()
        XCTAssertNil(kitchen.cooking?.liveSince)
        XCTAssertEqual(notified.count, 1, "The timer rings all the same")
        activities.refuses = false
        await live.show(kitchen)
        XCTAssertEqual(activities.shown.count, 1)
    }

    /// The app was closed for good while it was on the Lock Screen.
    func testWhatIsLeftFromAnotherTimeGoes() async {
        let old = CookingActivity.ContentState(chicken(), at: now)
        activities.shown = ["a", "b"].map { ShownActivity(id: $0, cooking: UUID(), isOver: false, state: old) }
        kitchen.resume(for: me)
        await live.show(kitchen)
        XCTAssertEqual(activities.ended, ["a", "b"])
    }

    func testSigningOutTakesItAway() async {
        await roast()
        kitchen.reset()
        await live.end()
        XCTAssertEqual(activities.shown, [])
    }

    func testTheLastChangeWins() async {
        await roast()
        kitchen.addMinute(1)
        let first = Task { await live.show(kitchen) }
        while activities.updates == 0, !first.isCancelled { await Task.yield() }
        kitchen.addMinute(1)
        await live.show(kitchen)
        await first.value
        XCTAssertEqual(state?.timers.first?.endsAt, kitchen.cooking?.timer(of: 1)?.endsAt)
    }

    // MARK: Its buttons

    /// iOS has started the app for the button: nobody has signed in yet and nothing has loaded.
    private func closed() {
        kitchen = model()
        reminders = RemindersModel(scheduler: scheduler, alarms: alarms, store: defaults)
        live = LiveCooking(activities)
    }

    func testOneMoreMinuteWithTheAppClosed() async throws {
        await roast()
        let cooking = try XCTUnwrap(kitchen.cooking), ends = try XCTUnwrap(cooking.timer(of: 1)).endsAt
        closed()
        await live.press(.addMinute(1), cooking.id, kitchen, reminders)
        XCTAssertEqual(state?.timers.first?.endsAt, ends + 60)
        XCTAssertEqual(scheduler.scheduled.last?.first { $0.kind == .timer }?.at, ends + 60)
        XCTAssertEqual(scheduler.users.last, me.user)
        let later = model()
        later.resume(for: me)
        XCTAssertEqual(later.cooking?.timer(of: 1)?.endsAt, ends + 60, "Written down")
    }

    func testDoneWithTheAppClosed() async throws {
        await roast()
        let id = try XCTUnwrap(kitchen.cooking).id
        closed()
        await live.press(.done(1), id, kitchen, reminders)
        XCTAssertEqual(kitchen.cooking?.done, [0, 1])
        XCTAssertEqual(state?.timers, [])
        XCTAssertEqual(notified, [])
        XCTAssertEqual(kitchen.cooking?.safety.seen, [], "Nobody saw the warnings on the cooking screen")
    }

    /// Its timer was stopped in the app, and the Lock Screen still shows it.
    func testDoneDoesntSkipAStepWhoseTimerWasStopped() async throws {
        await roast()
        let id = try XCTUnwrap(kitchen.cooking).id
        kitchen.stopTimer(1)
        wait(minutes: 1)
        await live.press(.done(1), id, kitchen, reminders)
        XCTAssertEqual(kitchen.cooking?.done, [0])
        XCTAssertNotNil(state?.open)
    }

    /// The eggs boil on when the oven's timer is stopped.
    func testDoneNextToAStoppedTimer() async throws {
        await roast()
        let id = try XCTUnwrap(kitchen.cooking).id
        kitchen.show(2)
        wait(minutes: 1)
        kitchen.startTimer(2)
        wait(minutes: 1)
        kitchen.stopTimer(1)
        wait(minutes: 1)
        await live.press(.done(2), id, kitchen, reminders)
        XCTAssertEqual(kitchen.cooking?.done, [0, 2])
        XCTAssertEqual(kitchen.cooking?.timers, [])
        XCTAssertEqual(kitchen.cooking?.step, 1)
        wait(minutes: 1)
        kitchen.startTimer(1)
        wait(minutes: 80)
        kitchen.finish(1)
        XCTAssertEqual(kitchen.cooking?.step, 3, "And the rest as ever")
    }

    /// The Lock Screen can lag behind what was done in the app.
    func testAnOldButtonChangesNothing() async throws {
        await roast()
        let id = try XCTUnwrap(kitchen.cooking).id
        wait(minutes: 1)
        kitchen.finish(1)
        wait(minutes: 1)
        let before = try XCTUnwrap(kitchen.cooking)
        for button in [CookingButtons.Button.addMinute(1), .done(1), .done(0), .addMinute(9), .done(-1), .catchUp] {
            await live.press(button, id, kitchen, reminders)
            XCTAssertEqual(kitchen.cooking, before, "\(button)")
        }
        XCTAssertEqual(state?.timers, [], "But it catches up")
    }

    func testAButtonOfAnotherCookingChangesNothing() async throws {
        await roast()
        let before = kitchen.cooking
        await live.press(.addMinute(1), UUID(), kitchen, reminders)
        await live.press(.done(1), UUID(), kitchen, reminders)
        XCTAssertEqual(kitchen.cooking, before)
    }

    func testAButtonAfterSigningOutDoesNothing() async throws {
        await roast()
        let id = try XCTUnwrap(kitchen.cooking).id
        kitchen.reset()
        await reminders.reset()
        closed()
        await live.press(.addMinute(1), id, kitchen, reminders)
        XCTAssertNil(kitchen.cooking)
        XCTAssertNil(kitchen.owner)
        XCTAssertEqual(notified, [])
        XCTAssertEqual(activities.shown, [])
    }

    // MARK: Alarms

    func testAnAlarmTakesTheNotificationsPlace() async {
        alarms = FakeAlarms(.allowed)
        await roast()
        XCTAssertEqual(alarms.set.map(\.step), [1])
        XCTAssertEqual(notified, [], "Both would ring")
        kitchen.stopTimer(1)
        await reminders.timersChanged(kitchen.cooking?.reminders ?? [], now: now)
        XCTAssertEqual(alarms.set, [])
    }

    func testOneThatCantBeSetIsNotified() async {
        alarms = FakeAlarms(.allowed)
        alarms.fails = [1]
        await roast()
        XCTAssertEqual(alarms.set, [])
        XCTAssertEqual(notified.count, 1)
    }

    func testWithoutPermissionItIsANotification() async {
        for current in [ReminderPermission.denied, .notAsked, nil] {
            alarms = FakeAlarms(current)
            reminders = RemindersModel(scheduler: scheduler, alarms: alarms, store: defaults)
            kitchen = model()
            await roast()
            XCTAssertEqual(alarms.set, [])
            XCTAssertEqual(notified.count, 1)
            XCTAssertTrue(reminders.ringsTimers)
        }
    }

    func testOnlyAlarmsAllowedRingsToo() async {
        alarms = FakeAlarms(.allowed)
        scheduler.current = .denied
        await roast()
        XCTAssertTrue(reminders.ringsTimers, "Nothing to warn about")
        XCTAssertEqual(alarms.set.count, 1)
        alarms.current = .denied
        await reminders.refresh(now: now)
        XCTAssertFalse(reminders.ringsTimers)
    }

    /// iOS takes only so many alarms. Without notifications nothing else rings, so the app has to say so and ring itself.
    func testOneThatNothingRingsForIsSaid() async {
        alarms = FakeAlarms(.allowed)
        alarms.fails = [1]
        scheduler.current = .denied
        await roast()
        XCTAssertEqual(alarms.set, [])
        XCTAssertEqual(notified, [])
        XCTAssertFalse(reminders.ringsTimers)
        scheduler.current = .allowed
        await reminders.refresh(now: now)
        XCTAssertTrue(reminders.ringsTimers)
        XCTAssertEqual(notified.count, 1)
        scheduler.current = .denied
        await reminders.refresh(now: now)
        XCTAssertFalse(reminders.ringsTimers)
        await reminders.reset()
        XCTAssertEqual(reminders.refusedAlarms, [])
        kitchen.stop()
        alarms.fails = []
        await roast()
        XCTAssertTrue(reminders.ringsTimers, "This one has its alarm")
    }

    /// The app's own sound is only for the one that has no alarm.
    func testOnlyTheRefusedOneNeedsTheAppsSound() async throws {
        alarms = FakeAlarms(.allowed)
        alarms.fails = [2]
        scheduler.current = .denied
        await roast()
        kitchen.show(2)
        wait(minutes: 1)
        kitchen.startTimer(2)
        let timers = try XCTUnwrap(kitchen.cooking).reminders
        await reminders.timersChanged(timers, now: now)
        XCTAssertEqual(alarms.set.map(\.step), [1])
        XCTAssertEqual(timers.filter { !reminders.rings($0.id) }.map(\.step), [2])
        XCTAssertFalse(reminders.ringsTimers, "The screen stays on, and the warning comes")
        scheduler.current = .allowed
        await reminders.refresh(now: now)
        XCTAssertTrue(timers.allSatisfy { reminders.rings($0.id) })
        alarms.current = .denied
        scheduler.current = .denied
        await reminders.refresh(now: now)
        XCTAssertFalse(timers.contains { reminders.rings($0.id) })
    }

    func testItAsksOnceAndMovesWhatRuns() async {
        alarms = FakeAlarms(.notAsked)
        await roast()
        XCTAssertEqual(notified.count, 1)
        await reminders.askForAlarms()
        XCTAssertEqual(alarms.asked, 1)
        XCTAssertEqual(alarms.set.count, 1)
        XCTAssertEqual(notified, [])
        await reminders.askForAlarms()
        XCTAssertEqual(alarms.asked, 1)
    }

    func testAskedAndRefusedItStaysANotification() async {
        alarms = FakeAlarms(.notAsked)
        alarms.answer = .denied
        await roast()
        await reminders.askForAlarms()
        await reminders.askForAlarms()
        XCTAssertEqual(alarms.asked, 1)
        XCTAssertEqual(notified.count, 1)
    }

    func testWithoutAlarmsInThisIOSNothingIsAsked() async {
        await roast()
        await reminders.askForAlarms()
        XCTAssertEqual(alarms.asked, 0)
    }

    func testAnEndedOneRingsOn() async {
        alarms = FakeAlarms(.allowed)
        await roast()
        wait(minutes: 81)
        await reminders.refresh(now: now)
        XCTAssertEqual(alarms.set, [])
        XCTAssertEqual(alarms.ringing.map(\.step), [1])
        kitchen.finish(1)
        await reminders.timersChanged(kitchen.cooking?.reminders ?? [], now: now)
        XCTAssertEqual(alarms.ringing, [], "Done")
    }

    func testSigningOutTakesTheAlarmsAway() async {
        alarms = FakeAlarms(.allowed)
        await roast()
        await reminders.reset()
        XCTAssertEqual(alarms.set, [])
        XCTAssertEqual(alarms.ringing, [])
    }
}
