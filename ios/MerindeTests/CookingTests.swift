import XCTest
@testable import Merinde

/// Times counted in minutes from when cooking began.
private let start = Date(timeIntervalSinceReferenceDate: 800_000_000 - 800_000_000.truncatingRemainder(dividingBy: 60))
private func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

private func step(
    _ minutes: Int, _ name: String? = nil, free: Bool = false, during: Int? = nil, uses: [Int] = [], cookThrough: Bool = false
) -> RecipeTimes.Step {
    RecipeTimes.Step(name: name, minutes: minutes, handsOff: free, during: during, uses: uses, cookThrough: cookThrough)
}

private func cook(
    _ steps: [RecipeTimes.Step]?, count: Int? = nil, ingredients: [Ingredient] = [], servings: Int = 4, readyBy: Double? = nil
) -> Cooking {
    let count = count ?? steps?.count ?? 0
    return Cooking(
        user: UUID(), household: UUID(), recipe: UUID(), variant: UUID(), version: UUID(), title: "Chicken",
        content: RecipeContent(servings: 4, totalMinutes: 30, ingredients: ingredients, steps: (0..<count).map { "Text \($0 + 1)" }),
        times: steps.map { RecipeTimes(totalMinutes: 1, handsOnMinutes: 0, steps: $0) }, servings: servings, readyBy: readyBy.map(at), now: start)
}

/// The example of docs/cooking-times.md, 100 minutes.
private let roastChicken = [
    step(10, "Season"), step(80, "Roast", free: true, cookThrough: true), step(15, "Salad", during: 2), step(10, "Rest", free: true),
]
/// 0 is hands-off, 1 to 3 alongside, 4 after all of them.
private let threeAlongside = [step(30, "Bake", free: true), step(5, during: 1), step(5, during: 1), step(5, during: 1), step(5)]

final class CookingTests: XCTestCase {
    private func minutes(_ date: Date?) -> Double? { date.map { $0.timeIntervalSince(start) / 60 } }

    // MARK: Order

    func testTheExampleFromTheDocs() {
        var chicken = cook(roastChicken)
        XCTAssertEqual(minutes(chicken.ready(at: start)), 100)
        XCTAssertEqual(chicken.visible, [0])
        chicken.finish(0, at: at(10))
        XCTAssertEqual(chicken.step, 1)
        XCTAssertFalse(chicken.isOpen(2), "Its oven isn't on yet")
        chicken.startTimer(1, at: at(10))
        XCTAssertEqual(chicken.visible, [0, 1, 2])
        XCTAssertEqual(chicken.meanwhile(1)?.step, 2)
        XCTAssertEqual(minutes(chicken.meanwhile(1)?.startBy), 75)
        chicken.open(2, at: at(70))
        chicken.finish(2, at: at(85))
        XCTAssertEqual(chicken.step, 1, "Back to the roast")
        XCTAssertNil(chicken.meanwhile(1))
        chicken.finish(1, at: at(90))
        XCTAssertTrue(chicken.timers.isEmpty)
        XCTAssertEqual(chicken.step, 3)
        chicken.startTimer(3, at: at(90))
        chicken.finish(3, at: at(100))
        XCTAssertEqual(chicken.finishedAt, at(100))
        XCTAssertEqual(minutes(chicken.ready(at: at(500))), 100)
    }

    func testAfterAStepAlongsideComesTheNextOneAlongside() {
        var baking = cook(threeAlongside)
        baking.startTimer(0, at: start)
        XCTAssertEqual(baking.visible, [0, 1], "One at a time")
        XCTAssertEqual(minutes(baking.meanwhile(0)?.startBy), 15, "All three have to fit")
        baking.open(1, at: at(1))
        baking.finish(1, at: at(6))
        XCTAssertEqual(baking.step, 2)
        baking.finish(2, at: at(11))
        XCTAssertEqual(baking.step, 3)
        XCTAssertFalse(baking.isOpen(4))
        baking.finish(3, at: at(16))
        XCTAssertEqual(baking.step, 0)
        baking.finish(0, at: at(30))
        XCTAssertEqual(baking.step, 4)
    }

    /// The oven is off before the salad is made.
    func testTheParentIsDoneFirst() {
        var baking = cook(threeAlongside)
        baking.startTimer(0, at: start)
        baking.open(1, at: at(1))
        baking.finish(0, at: at(30))
        XCTAssertEqual(baking.step, 1, "What is open stays open")
        baking.finish(1, at: at(31))
        XCTAssertEqual(baking.step, 2)
        baking.finish(2, at: at(32))
        baking.finish(3, at: at(33))
        XCTAssertEqual(baking.step, 4, "Not back to one that is done")
    }

    func testFinishingAStepThatIsntPossibleOrDoneDoesNothing() {
        var chicken = cook(roastChicken)
        for wrong in [-1, 1, 2, 3, 4] { chicken.finish(wrong, at: start) }
        XCTAssertTrue(chicken.done.isEmpty)
        chicken.finish(0, at: at(1))
        let before = chicken
        chicken.finish(0, at: at(2))
        chicken.open(0, at: at(2))
        XCTAssertEqual(chicken, before)
    }

    /// Only the nearest before it that is hands-off and not alongside another itself.
    func testWrongDuringCountsAsNone() {
        func parents(_ steps: [RecipeTimes.Step]) -> [Int?] { cook(steps).parents }
        XCTAssertEqual(parents([step(5), step(5, during: 1)]), [nil, nil], "The cook is busy")
        XCTAssertEqual(parents([step(5, free: true), step(5, during: 2)]), [nil, nil], "Itself")
        XCTAssertEqual(parents([step(5, free: true), step(5, during: 0), step(5, during: -3)]), [nil, nil, nil])
        XCTAssertEqual(parents([step(5, during: 2), step(5, free: true)]), [nil, nil], "A later one")
        XCTAssertEqual(parents([step(5, free: true), step(5), step(5, during: 1)]), [nil, nil, nil], "Not the nearest")
        XCTAssertEqual(parents([step(5, free: true), step(5, free: true, during: 1), step(5, during: 2)]), [nil, 0, nil], "Alongside itself")
        XCTAssertEqual(parents([step(5, free: true), step(5, during: 1), step(5, during: 1)]), [nil, 0, 0])
    }

    func testWithoutTimesTheStepsComeOneAfterTheOther() {
        var plain = cook(nil, count: 2)
        XCTAssertNil(plain.ready(at: start))
        XCTAssertFalse(plain.canStartTimer(0))
        plain.startTimer(0, at: start)
        XCTAssertTrue(plain.timers.isEmpty)
        plain.finish(0, at: at(1))
        XCTAssertEqual(plain.step, 1)
        plain.finish(1, at: at(2))
        XCTAssertTrue(plain.isFinished)
        XCTAssertNil(cook([step(5)], count: 2).times, "They don't fit the steps")
        XCTAssertTrue(cook(nil, count: 0).isFinished)
    }

    func testTimesThatComeLaterAreAddedOnce() {
        var plain = cook(nil, count: 4)
        plain.finish(0, at: at(1))
        plain.add(RecipeTimes(totalMinutes: 1, handsOnMinutes: 1, steps: [step(1)]))
        XCTAssertNil(plain.times)
        plain.add(RecipeTimes(totalMinutes: 100, handsOnMinutes: 25, steps: roastChicken))
        XCTAssertTrue(plain.canStartTimer(1))
        XCTAssertEqual(plain.done, [0])
        let before = plain
        plain.add(RecipeTimes(totalMinutes: 1, handsOnMinutes: 1, steps: Array(repeating: step(1), count: 4)))
        XCTAssertEqual(plain, before)
    }

    // MARK: Timers

    private func roasting() -> Cooking {
        var cooking = cook(roastChicken)
        cooking.finish(0, at: start)
        cooking.startTimer(1, at: start)
        return cooking
    }

    /// Nothing counts down: with the app closed over the end it is just later.
    func testATimerIsTheMomentItEnds() throws {
        let kept = try JSONDecoder().decode(Cooking.self, from: JSONEncoder().encode(roasting()))
        XCTAssertEqual(kept, roasting().with(id: kept))
        let timer = try XCTUnwrap(kept.timer(of: 1))
        XCTAssertEqual(minutes(timer.endsAt), 80)
        XCTAssertEqual(timer.secondsLeft(at: at(79)), 60)
        XCTAssertEqual(timer.secondsLeft(at: at(79.99)), 1)
        XCTAssertFalse(timer.hasEnded(at: at(79.99)))
        XCTAssertEqual(timer.share(at: at(40)), 0.5)
        XCTAssertTrue(kept.ended(at: at(79)).isEmpty)
        XCTAssertEqual(kept.ended(at: at(80)).map(\.step), [1])
        XCTAssertEqual(kept.ended(at: at(3_000)).map(\.step), [1], "The next day it still says so")
        XCTAssertEqual(timer.secondsLeft(at: at(3_000)), 0)
        XCTAssertEqual(timer.share(at: at(3_000)), 0)
        XCTAssertFalse(kept.done.contains(1), "Only the cook knows whether it is done")
        // Someone set the clock an hour back, then forward.
        XCTAssertEqual(timer.secondsLeft(at: at(-60)), 140 * 60)
        XCTAssertEqual(timer.share(at: at(-60)), 1)
        XCTAssertTrue(timer.hasEnded(at: at(90)))
    }

    func testTimersEndOnAWholeSecond() {
        var cooking = cook([step(1, free: true)])
        cooking.startTimer(0, at: start.addingTimeInterval(0.25))
        XCTAssertEqual(cooking.timers[0].endsAt, start.addingTimeInterval(60))
        XCTAssertEqual(cooking.timers[0].secondsLeft(at: start.addingTimeInterval(0.25)), 60, "1:00, not 1:01")
        cooking.addMinute(0, at: start.addingTimeInterval(200.5))
        XCTAssertEqual(cooking.timers[0].endsAt, start.addingTimeInterval(260))
    }

    func testSeveralAtOnce() {
        var cooking = cook([step(30, free: true), step(10, free: true, during: 1), step(5)])
        cooking.startTimer(0, at: start)
        cooking.open(1, at: at(1))
        cooking.startTimer(1, at: at(1))
        XCTAssertEqual(cooking.running(at: at(5)).map(\.step), [1, 0], "The next one to end is first")
        XCTAssertEqual(cooking.running(at: at(15)).map(\.step), [0])
        XCTAssertEqual(cooking.ended(at: at(15)).map(\.step), [1])
        XCTAssertEqual(cooking.ended(at: at(31)).map(\.step), [1, 0])
        cooking.finish(0, at: at(31))
        XCTAssertEqual(cooking.ended(at: at(31)).map(\.step), [1])
        XCTAssertEqual(cooking.step, 1)
    }

    func testOneMoreMinute() {
        var cooking = roasting()
        cooking.addMinute(1, at: at(10))
        XCTAssertEqual(minutes(cooking.timers[0].endsAt), 81)
        XCTAssertEqual(cooking.timers[0].length, 81 * 60)
        cooking.addMinute(1, at: at(100))
        XCTAssertEqual(minutes(cooking.timers[0].endsAt), 101, "From now, not from when it ended")
        XCTAssertEqual(cooking.timers[0].share(at: at(100)), 1)
        cooking.addMinute(1, at: at(100))
        XCTAssertEqual(minutes(cooking.timers[0].endsAt), 102)
        cooking.addMinute(3, at: at(100))
        XCTAssertEqual(cooking.timers.count, 1)
    }

    func testStoppingATimer() {
        var cooking = roasting()
        cooking.startTimer(1, at: at(5))
        XCTAssertEqual(minutes(cooking.timers[0].endsAt), 80, "It runs already")
        cooking.open(2, at: at(5))
        cooking.stopTimer(1, at: at(6))
        XCTAssertTrue(cooking.timers.isEmpty)
        XCTAssertEqual(cooking.step, 1, "The salad waits for the oven again")
        XCTAssertTrue(cooking.canStartTimer(1))
        XCTAssertFalse(cooking.canStartTimer(0), "Busy and done")
        cooking.startTimer(1, at: at(10))
        XCTAssertEqual(minutes(cooking.timers[0].endsAt), 90)
    }

    func testWhatVoiceOverSaysByItself() {
        var cooking = cook([step(6, free: true), step(1, free: true, during: 1)])
        cooking.startTimer(0, at: start)
        func next(_ after: Double) -> [[Double]] { cooking.nextMilestones(after: at(after)).map { [self.minutes($0.at)!, Double($0.minutesLeft)] } }
        XCTAssertEqual(next(0), [[1, 5]])
        XCTAssertEqual(next(1), [[5, 1]])
        XCTAssertEqual(next(5), [[6, 0]])
        XCTAssertEqual(next(6), [])
        cooking.open(1, at: at(5))
        cooking.startTimer(1, at: at(5))
        XCTAssertEqual(next(5), [[6, 0], [6, 0]], "Both end together, and one of a minute doesn't begin with it")
    }

    // MARK: Ready

    func testAStepOpenedAgainHasBeenGoingOnSinceTheFirstTime() {
        var baking = cook(threeAlongside)
        baking.startTimer(0, at: start)
        baking.open(1, at: at(0))
        baking.open(0, at: at(2))
        baking.open(1, at: at(4))
        // 1 min left of it, then 5 and 5, all inside the 30; the last takes 5.
        baking.finish(0, at: at(4))
        XCTAssertEqual(minutes(baking.ready(at: at(4))), 4 + 1 + 5 + 5 + 5)
    }

    /// One that was opened before and left again waits: only the timer goes on.
    func testOnlyTheOpenStepIsGoingOn() {
        var baking = cook([step(10, free: true), step(20, during: 1)])
        baking.startTimer(0, at: start)
        baking.open(1, at: at(0))
        XCTAssertEqual(minutes(baking.ready(at: at(5))), 20)
        baking.open(0, at: at(3))
        XCTAssertEqual(minutes(baking.ready(at: at(5))), 25)
    }

    func testReadyMovesWithTheCook() {
        var chicken = cook(roastChicken, readyBy: 105)
        XCTAssertEqual(minutes(chicken.ready(at: at(4))), 100, "Under way since it was opened")
        XCTAssertEqual(minutes(chicken.ready(at: at(25))), 115, "It takes longer")
        XCTAssertEqual(chicken.minutesLate(at: at(25)), 10)
        XCTAssertNil(chicken.minutesLate(at: at(4)))
        chicken.finish(0, at: at(5))
        XCTAssertEqual(minutes(chicken.ready(at: at(5))), 95, "Faster")
        XCTAssertEqual(minutes(chicken.ready(at: at(15))), 105, "The oven waits for a tap")
        chicken.startTimer(1, at: at(15))
        XCTAssertEqual(minutes(chicken.ready(at: at(50))), 105)
        XCTAssertEqual(minutes(chicken.ready(at: at(90))), 115, "15 minutes of salad are still to do, then it rests")
        chicken.addMinute(1, at: at(90))
        XCTAssertEqual(minutes(chicken.ready(at: at(90))), 115)
    }

    /// The bread rises for 20 minutes, and what is done meanwhile takes 40.
    func testAlongsideCanTakeLonger() {
        var bread = cook([step(20, free: true), step(40, during: 1), step(10)])
        XCTAssertEqual(minutes(bread.ready(at: start)), 50)
        bread.startTimer(0, at: start)
        XCTAssertLessThan(bread.meanwhile(0)!.startBy, start)
        bread.open(1, at: at(5))
        XCTAssertEqual(minutes(bread.ready(at: at(5))), 55)
    }

    func testReadyIsWholeMinutesAndNoneWithoutATimeToKeep() {
        let chicken = cook(roastChicken)
        XCTAssertEqual(minutes(chicken.ready(at: at(20.5))), 111)
        XCTAssertNil(chicken.minutesLate(at: at(500)))
        XCTAssertEqual(CookingText.ready(chicken, at: start), "Ready at about \(ReadyByText.time(at(100)))")
        let late = cook(roastChicken, readyBy: 90)
        XCTAssertEqual(CookingText.ready(late, at: start), "Ready at \(ReadyByText.time(at(100))) · 10 min late")
    }

    // MARK: Amounts and texts

    private let oil = Ingredient(name: "Oil", quantity: 3, unit: "tbsp", allergens: [], productID: nil)
    private let salt = Ingredient(name: "Salt", quantity: nil, unit: nil, allergens: [], productID: nil)
    private let meat = Ingredient(name: "Chicken", quantity: 1, unit: "kg", allergens: [], productID: nil)

    func testAStepShowsWhatItUses() {
        let steps = [step(5, uses: [3, 1, 9, 0]), step(5, uses: [1]), step(5)]
        let cooking = cook(steps, ingredients: [oil, salt, meat], servings: 8)
        XCTAssertEqual(cooking.amounts(of: 0).map(\.index), [0, 2], "In the recipe's order, without what isn't there")
        XCTAssertEqual(cooking.amounts(of: 0).map(\.isShared), [true, false])
        XCTAssertEqual(cooking.amounts(of: 0).map(\.ingredient.quantity), [6, 2], "For the servings")
        XCTAssertEqual(CookingText.amount(cooking.amounts(of: 0)[0]), "of 6 tbsp")
        XCTAssertEqual(CookingText.amount(cooking.amounts(of: 0)[1]), "2 kg")
        XCTAssertTrue(cooking.amounts(of: 2).isEmpty)
        XCTAssertTrue(CookingText.servings(cooking).contains("8"))
        XCTAssertTrue(CookingText.servings(cooking).contains("4"), "The text says amounts for what it was written for")
    }

    /// Better too much than a step without its amounts.
    func testAllAmountsWhenNobodyKnowsWhatAStepUses() {
        let all = [oil, salt, meat]
        for cooking in [cook(nil, count: 2, ingredients: all), cook([step(5), step(5)], ingredients: all), cook([step(5, uses: [7]), step(5)], ingredients: all)] {
            XCTAssertEqual(cooking.amounts(of: 1).map(\.index), [0, 1, 2])
            XCTAssertEqual(cooking.amounts(of: 1).map(\.isShared), [false, false, false])
        }
    }

    func testTexts() {
        XCTAssertEqual(CookingText.left(59), "0:59")
        XCTAssertEqual(CookingText.left(3_600), "1:00:00")
        XCTAssertEqual(CookingText.left(0), "0:00")
        XCTAssertEqual(CookingText.name(0, of: cook([step(1, "  ")])), "Step 1")
        XCTAssertEqual(CookingText.name(0, of: cook([step(1, " Roast ")])), "Roast")
        XCTAssertEqual(CookingText.name(1, of: cook(nil, count: 2)), "Step 2")
        let tomorrow = Day(start).adding(days: 1).date
        XCTAssertNotEqual(CookingText.time(tomorrow, from: start), ReadyByText.time(tomorrow), "With its day")
    }

    // MARK: Notifications

    func testTheNotificationSaysWhatToCheck() {
        let timers = roasting().reminders
        XCTAssertEqual(timers.map(\.title), ["Time's up: Roast"])
        XCTAssertEqual(timers[0].body, "Chicken. Check that it's cooked through.")
        XCTAssertEqual(timers[0].endsAt, at(80))
        var other = roasting()
        XCTAssertNotEqual(other.reminders[0].id, timers[0].id, "Of another cooking")
        let id = other.reminders[0].id
        other.addMinute(1, at: at(1))
        XCTAssertEqual(other.reminders[0].id, id, "It moves instead of coming twice")
    }
}

private extension Cooking {
    /// The same but for the ids, which are made anew each time.
    func with(id other: Cooking) -> Cooking {
        var copy = Cooking(
            id: other.id, user: other.user, household: other.household, recipe: other.recipe, variant: other.variant, version: other.version,
            title: title, content: content, times: times, servings: servings, now: start)
        copy.finish(0, at: start)
        copy.startTimer(1, at: start)
        return copy
    }
}

@MainActor
final class CookingModelTests: XCTestCase {
    private let store = PhoneStore(folder: .temporaryDirectory.appending(path: "cooking-\(UUID().uuidString)"))
    private var now = start
    private lazy var model = CookingModel(store: store) { [unowned self] in now }
    private let me = CookingModel.Owner(user: UUID(), household: UUID())
    private let ana = UUID(), mihai = UUID()
    private let fakeRecipes = FakeRecipeService(), fakePlan = FakePlanService(), fakePantry = FakePantryService()
    private lazy var recipes = RecipesModel(service: fakeRecipes)
    private let defaults = UserDefaults(suiteName: "cooking-tests")!
    private lazy var plan = PlanModel(service: fakePlan, store: defaults)
    private lazy var pantry = PantryModel(service: fakePantry)

    override func tearDown() {
        store.erase("cooking.json")
        UserDefaults().removePersistentDomain(forName: "cooking-tests")
    }

    private func cooking(_ steps: [RecipeTimes.Step] = roastChicken, variant: UUID = UUID(), for owner: CookingModel.Owner? = nil) -> Cooking {
        let owner = owner ?? me
        return Cooking(
            user: owner.user, household: owner.household, recipe: UUID(), variant: variant, version: UUID(), title: "Chicken",
            content: RecipeContent(servings: 4, totalMinutes: 30, ingredients: [], steps: steps.map { _ in "Text" }),
            times: RecipeTimes(totalMinutes: 1, handsOnMinutes: 0, steps: steps), servings: 4, now: now)
    }

    /// Later than any double tap.
    private func wait(_ seconds: TimeInterval = 5) { now += seconds }

    private func reopened(_ owner: CookingModel.Owner? = nil) -> CookingModel {
        let model = CookingModel(store: store) { [unowned self] in now }
        model.resume(for: owner ?? me)
        return model
    }

    // MARK: Kept

    func testAClosedAppGoesOnWhereItWas() {
        model.resume(for: me)
        model.begin(cooking())
        wait()
        model.finish(0)
        wait()
        model.startTimer(1)
        wait(81 * 60)
        let again = reopened()
        XCTAssertEqual(again.cooking, model.cooking)
        XCTAssertEqual(again.shown, 1)
        XCTAssertEqual(again.cooking?.ended(at: now).map(\.step), [1])
    }

    func testItIsOnePersonsInOneHousehold() {
        model.resume(for: me)
        model.begin(cooking())
        XCTAssertNil(reopened(.init(user: UUID(), household: me.household)).cooking)
        XCTAssertNil(reopened().cooking, "And it is gone from the phone")
        model.begin(cooking(variant: UUID()))
        model.stopForWanted()
        XCTAssertNotNil(reopened().cooking)
        XCTAssertNil(reopened(.init(user: me.user, household: UUID())).cooking)
    }

    func testSigningOutErasesIt() {
        model.resume(for: me)
        model.begin(cooking())
        model.ask(for: UUID())
        model.reset()
        XCTAssertNil(model.cooking)
        XCTAssertNil(model.asked)
        XCTAssertNil(model.owner)
        XCTAssertNil(reopened().cooking)
    }

    func testNobodyKnowsWhatIsBeingCookedBeforeItIsReadOnce() {
        XCTAssertNil(model.owner)
        model.resume(for: me)
        model.begin(cooking())
        let before = model.cooking
        model.resume(for: me)
        XCTAssertEqual(model.cooking, before)
        store.write("nonsense", to: "cooking.json")
        XCTAssertNil(reopened().cooking)
    }

    // MARK: Which recipe

    func testAnotherRecipeAsksFirst() {
        model.resume(for: me)
        let soup = cooking(), pie = cooking()
        model.begin(soup)
        model.begin(pie)
        XCTAssertEqual(model.cooking?.id, soup.id)
        XCTAssertEqual(model.wanted?.id, pie.id)
        model.keepCooking()
        XCTAssertNil(model.wanted)
        XCTAssertEqual(reopened().cooking?.id, soup.id)
        model.begin(pie)
        model.stopForWanted()
        XCTAssertEqual(model.cooking?.id, pie.id)
        XCTAssertNil(model.wanted)
        XCTAssertEqual(reopened().cooking?.id, pie.id)
    }

    func testTheSameRecipeAgainGoesOn() {
        model.resume(for: me)
        let soup = cooking()
        model.begin(soup)
        wait()
        model.finish(0)
        model.begin(cooking(variant: soup.variant))
        XCTAssertNil(model.wanted)
        XCTAssertEqual(model.cooking?.step, 1)
    }

    /// Another cooking of the same recipe, for this meal or none.
    private func again(_ soup: Cooking, for meal: Cooking.Meal?) -> Cooking {
        Cooking(
            user: me.user, household: me.household, recipe: soup.recipe, variant: soup.variant, version: soup.version, title: "Chicken",
            content: soup.content, times: soup.times, servings: 8, meal: meal, now: now)
    }

    func testOnlyAnotherMealIsAnotherPot() {
        model.resume(for: me)
        let tonight = MealPlace(day: Day(), meal: .dinner), mine = Cooking.Meal(id: UUID(), place: tonight, people: [ana])
        let soup = again(cooking([step(5)]), for: mine)
        model.begin(soup)
        for other in [
            Cooking.Meal(id: UUID(), place: tonight, people: [mihai]), Cooking.Meal(id: UUID(), place: tonight, people: nil),
            Cooking.Meal(id: UUID(), place: MealPlace(day: Day(), meal: .lunch), people: [ana]),
        ] {
            model.begin(again(soup, for: other))
            XCTAssertNotNil(model.wanted, "\(other)")
            XCTAssertNil(model.wantedAgain, "Another one, not this one again")
            model.keepCooking()
        }
        // Saved again it has a new id, and from Recipes nobody knows better.
        for same in [mine, Cooking.Meal(id: UUID(), place: tonight, people: [ana]), nil] {
            model.putAside()
            XCTAssertTrue(model.goesOn(soup.variant, for: again(soup, for: same).target))
            model.begin(again(soup, for: same))
            XCTAssertNil(model.wanted)
            XCTAssertTrue(model.isShown)
            XCTAssertEqual(model.cooking?.id, soup.id)
        }
        wait()
        model.finish(0)
        model.putAside()
        model.begin(again(soup, for: mine))
        XCTAssertNil(model.wanted, "Back to its end: it isn't saved yet")
        XCTAssertEqual(model.cooking?.id, soup.id)
    }

    /// Left in the evening and forgotten.
    func testLeftSinceYesterdayItAsksWhichPotItIs() {
        model.resume(for: me)
        now = TimeOfDay(minutes: 20 * 60).on(Day(start))
        let evening = now, soup = again(cooking([step(180, free: true), step(5)]), for: nil), page = soup.target
        model.begin(soup)
        wait()
        model.startTimer(0)
        let rings = model.cooking!.timers[0].endsAt
        model.putAside()
        XCTAssertTrue(model.goesOn(soup.variant, for: page))
        now = evening + 2.5 * 3600
        model.comeBack()
        model.putAside()
        now = TimeOfDay(minutes: 1).on(Day(start).adding(days: 1))
        XCTAssertEqual(model.leftSince, rings, "The timer was the last thing that happened")
        model.addMinute(0)
        XCTAssertNil(model.leftSince, "A timer runs: it is the one on the stove")
        XCTAssertTrue(model.goesOn(soup.variant, for: page))
        now += 61
        XCTAssertNil(model.leftSince, "It rang today")
        now += 24 * 3600
        XCTAssertTrue(model.isOnStove(soup.variant, for: page))
        XCTAssertFalse(model.goesOn(soup.variant, for: page), "The button doesn't promise it")
        model.begin(again(soup, for: nil))
        XCTAssertNotNil(model.wantedAgain)
        XCTAssertTrue(model.isAside, "Nothing without an answer")
        model.goOn()
        XCTAssertNil(model.wanted)
        XCTAssertTrue(model.isShown)
        XCTAssertEqual(model.cooking?.id, soup.id)
        XCTAssertNil(model.leftSince, "They said it is this one")
        model.putAside()
        XCTAssertNil(model.leftSince)
        now += 24 * 3600
        let new = again(soup, for: nil)
        model.begin(new)
        XCTAssertNotNil(model.wantedAgain)
        model.stopForWanted()
        XCTAssertEqual(model.cooking?.id, new.id)
        XCTAssertNil(model.leftSince)
    }

    func testATimerOverMidnightIsStillThisPot() {
        model.resume(for: me)
        now = TimeOfDay(minutes: 23 * 60).on(Day(start))
        let soup = again(cooking([step(180, free: true), step(5)]), for: nil)
        model.begin(soup)
        wait()
        model.startTimer(0)
        model.putAside()
        now += 2 * 3600
        XCTAssertNil(model.leftSince)
        XCTAssertTrue(model.goesOn(soup.variant, for: soup.target))
    }

    /// A pot from Monday stays Monday's when someone only opens it on Wednesday.
    func testLookingAtAnOldPotDoesntMakeItTodays() {
        model.resume(for: me)
        now = TimeOfDay(minutes: 12 * 60).on(Day(start))
        let soup = again(cooking([step(5), step(60, free: true), step(5), step(5)]), for: nil), page = soup.target
        model.begin(soup)
        wait()
        model.finish(0)
        wait()
        let monday = now
        model.startTimer(1)
        model.stopTimer(1)
        now += 2 * 24 * 3600
        // The app was closed with cooking on the screen.
        let back = reopened()
        XCTAssertTrue(back.isShown)
        XCTAssertEqual(back.leftSince, monday, "Also before it is closed")
        back.show(0)
        back.backToOpen()
        back.show(1)
        back.putAside()
        back.comeBack()
        back.putAside()
        XCTAssertEqual(back.leftSince, monday)
        XCTAssertFalse(back.goesOn(soup.variant, for: page))
        XCTAssertEqual(reopened().leftSince, monday)
        wait()
        back.finish(1)
        XCTAssertNil(back.leftSince, "Something was done")
        XCTAssertTrue(back.goesOn(soup.variant, for: page))
    }

    /// Each of them alone.
    func testWhatCountsAsTheLastThingDone() {
        let steps = [step(60, free: true), step(5, during: 1), step(5, during: 1), step(5)]
        func last(_ change: (inout Cooking) -> Void, _ done: (inout Cooking, Date) -> Void) -> Bool {
            var cooking = self.cooking(steps)
            change(&cooking)
            let later = now + 3600 * 30
            done(&cooking, later)
            return cooking.lastTouched(at: later) == later
        }
        let begun = now
        XCTAssertTrue(last({ _ in }) { $0.startTimer(0, at: $1) })
        XCTAssertTrue(last({ $0.startTimer(0, at: begun) }) { $0.addMinute(0, at: $1) })
        XCTAssertTrue(last({ $0.startTimer(0, at: begun) }) { $0.stopTimer(0, at: $1) })
        XCTAssertFalse(last({ $0.startTimer(0, at: begun) }) { $0.open(1, at: $1) }, "A swipe opens it")
        XCTAssertTrue(last({ $0.startTimer(0, at: begun) }) { $0.finish(1, at: $1) }, "Another one is open")
        XCTAssertTrue(last({ _ in }) { $0.goOn(at: $1) })
        XCTAssertFalse(last({
            $0.startTimer(0, at: begun)
            $0.open(1, at: begun)
        }) { $0.open(0, at: $1) }, "Back to one that is open")
        XCTAssertFalse(last({ _ in }) { $0.addMinute(0, at: $1) }, "No timer")
        XCTAssertFalse(last({ _ in }) { $0.asideSince = $1 })
        XCTAssertEqual(cooking(steps).lastTouched(at: now + 60), now, "Its beginning")
    }

    /// Written by a version that didn't keep when something was last done.
    func testOpeningAStepOfAnOlderFileIsOnlyLooking() throws {
        var cooking = cooking([step(60, free: true), step(5, during: 1), step(5)])
        cooking.startTimer(0, at: now)
        var file = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(cooking)) as? [String: Any])
        XCTAssertNotNil(file.removeValue(forKey: "touchedAt"))
        var old = try JSONDecoder().decode(Cooking.self, from: JSONSerialization.data(withJSONObject: file))
        old.open(1, at: now + 3600 * 30)
        XCTAssertEqual(old.step, 1)
        XCTAssertEqual(old.lastDone.timeIntervalSince(now), 0, accuracy: 0.001)
    }

    /// The oven was stopped, and the eggs beside it boil on: their pill opens them.
    func testATimerNextToAStoppedOneOpens() {
        model.resume(for: me)
        model.begin(cooking([step(60, free: true), step(10, free: true, during: 1), step(5, during: 1), step(5)]))
        wait()
        model.startTimer(0)
        wait()
        model.show(1)
        wait()
        model.startTimer(1)
        wait()
        model.stopTimer(0)
        XCTAssertEqual(model.shown, 0)
        model.show(1)
        XCTAssertEqual(model.shown, 1)
        XCTAssertEqual(model.neighbour(-1), 0)
        model.show(0)
        XCTAssertEqual(model.neighbour(1), 1, "A swipe gets there too")
        model.show(1)
        wait()
        let boiling = model.cooking
        model.stopTimer(1)
        XCTAssertEqual(model.shown, 0, "It has to wait for the oven again")
        var done = boiling
        done?.finish(1, at: now)
        XCTAssertEqual(done?.step, 0, "Not the next one beside the oven, which is off")
    }

    /// With notifications off, only the open app rings.
    func testTheScreenStaysOnOnlyForATimerThatRuns() {
        model.resume(for: me)
        XCTAssertFalse(model.needsScreen(at: now, ringsItself: true))
        model.begin(cooking([step(10, free: true), step(5)]))
        XCTAssertTrue(model.needsScreen(at: now, ringsItself: false), "On the screen")
        wait()
        model.putAside()
        XCTAssertFalse(model.needsScreen(at: now, ringsItself: true))
        model.startTimer(0)
        XCTAssertTrue(model.needsScreen(at: now, ringsItself: true))
        XCTAssertFalse(model.needsScreen(at: now, ringsItself: false))
        now += 601
        XCTAssertFalse(model.needsScreen(at: now, ringsItself: true), "It has rung, answered or not")
        model.comeBack()
        for step in 0...1 {
            wait()
            model.finish(step)
        }
        XCTAssertFalse(model.needsScreen(at: now, ringsItself: true), "All steps are done")
    }

    // MARK: Put aside

    func testPutAsideItGoesOn() {
        model.resume(for: me)
        model.begin(cooking())
        wait()
        model.finish(0)
        wait()
        model.startTimer(1)
        XCTAssertTrue(model.isShown)
        let before = model.cooking
        model.putAside()
        XCTAssertFalse(model.isShown)
        XCTAssertTrue(model.isAside)
        XCTAssertEqual(model.cooking?.timers, before?.timers)
        XCTAssertEqual(model.cooking?.step, 1)
        XCTAssertEqual(model.cooking?.reminders, before?.reminders, "It still rings")
        let again = reopened()
        XCTAssertTrue(again.isAside, "A closed app opens where they were")
        XCTAssertEqual(again.cooking?.timers, before?.timers)
        again.comeBack()
        XCTAssertEqual(again.cooking, before)
        XCTAssertTrue(reopened().isShown)
        again.putAside()
        again.stop()
        XCTAssertFalse(again.isAside)
        XCTAssertNil(reopened().cooking)
    }

    /// "Finish" isn't where the bar was, but the tap that opens cooking is quickly a double one.
    func testTheSecondTapOnTheBarDoesntFinishAStep() {
        model.resume(for: me)
        model.begin(cooking())
        wait()
        model.putAside()
        wait()
        model.comeBack()
        now += 0.2
        model.finish(0)
        XCTAssertEqual(model.cooking?.done, [])
    }

    func testStartCookingWithSomethingPutAside() {
        model.resume(for: me)
        let soup = cooking()
        model.begin(soup)
        model.putAside()
        let pie = cooking()
        model.begin(pie)
        XCTAssertEqual(model.wanted?.id, pie.id)
        XCTAssertTrue(model.isAside, "Asked where they are")
        model.keepCooking()
        XCTAssertTrue(model.isAside)
        model.begin(cooking(variant: soup.variant))
        XCTAssertNil(model.wanted)
        XCTAssertTrue(model.isShown, "The same: back to it")
        XCTAssertEqual(model.cooking?.id, soup.id)
        model.putAside()
        model.begin(pie)
        model.stopForWanted()
        XCTAssertTrue(model.isShown)
        XCTAssertEqual(model.cooking?.id, pie.id)
    }

    /// Rice for 10 minutes, and beans beside it for 5.
    func testAnEndedTimerWaitsForAnAnswer() {
        model.resume(for: me)
        model.begin(cooking([step(10, free: true), step(5, free: true, during: 1), step(5)]))
        wait()
        model.startTimer(0)
        wait()
        model.show(1)
        wait()
        model.startTimer(1)
        now += 6 * 60
        XCTAssertNil(model.unanswered(at: now), "The cooking screen has a card of its own")
        model.putAside()
        XCTAssertEqual(model.unanswered(at: now)?.step, 1)
        XCTAssertNil(model.unanswered(at: now - 5 * 60))
        model.answerLater(model.unanswered(at: now)!)
        XCTAssertNil(model.unanswered(at: now))
        XCTAssertEqual(CookingText.aside(model.cooking!, at: now), CookingText.ended("Step 2"), "The bar goes on saying it")
        now += 5 * 60
        XCTAssertEqual(model.unanswered(at: now)?.step, 0, "Another one")
        model.addMinute(1)
        XCTAssertEqual(model.unanswered(at: now)?.step, 0)
        model.answerLater(model.unanswered(at: now)!)
        XCTAssertNil(model.unanswered(at: now))
        now += 61
        XCTAssertEqual(model.unanswered(at: now)?.step, 1, "It rang again")
        model.finish(1)
        XCTAssertNil(model.unanswered(at: now))
        XCTAssertNotNil(reopened().unanswered(at: now), "Nobody knows by now who saw it")
    }

    func testWhatTheBarSays() {
        model.resume(for: me)
        model.begin(cooking())
        func bar() -> String { CookingText.aside(model.cooking!, at: now) }
        XCTAssertEqual(bar(), "Step 1 of 4 · Season")
        wait()
        model.finish(0)
        wait()
        model.startTimer(1)
        XCTAssertEqual(bar(), "Roast 1:20:00")
        XCTAssertEqual(CookingText.aside(model.cooking!, at: now, CookingText.spokenLeft), CookingText.spokenLeft("Roast", 4800))
        now += 80 * 60
        XCTAssertEqual(bar(), "Time's up: Roast")
        for step in 1...3 {
            model.finish(step)
            wait()
        }
        XCTAssertEqual(bar(), "All steps are done")
    }

    func testStartCookingFromAReminderIsForNow() {
        let meal = UUID()
        model.ask(for: meal)
        wait(60)
        XCTAssertEqual(model.takeAsked(), meal)
        XCTAssertNil(model.takeAsked(), "Once")
        model.ask(for: meal)
        wait(10 * 60)
        XCTAssertNil(model.takeAsked(), "The internet is back, and they do something else")
        XCTAssertNil(model.asked)
    }

    // MARK: Taps

    func testTheSecondTapOfTwoDoesntFinishTheNextStep() {
        model.resume(for: me)
        model.begin(cooking([step(5), step(5), step(5)]))
        model.finish(0)
        XCTAssertEqual(model.shown, 0, "Still the tap on Start cooking")
        wait()
        model.finish(0)
        now += 0.3
        model.finish(1)
        XCTAssertEqual(model.cooking?.done, [0])
        now += 0.4
        model.finish(1)
        XCTAssertEqual(model.cooking?.done, [0, 1], "A quick cook")
        // The clock is set back by an hour: taps go on counting.
        now -= 3600
        model.finish(2)
        XCTAssertEqual(model.cooking?.isFinished, true)
    }

    func testStartingATimerTwiceDoesntFinishItsStep() {
        model.resume(for: me)
        model.begin(cooking([step(5, free: true), step(5)]))
        wait()
        model.startTimer(0)
        now += 0.2
        model.finish(0)
        XCTAssertEqual(model.cooking?.timers.count, 1)
        // Each tap on +1 counts.
        model.addMinute(0)
        model.addMinute(0)
        XCTAssertEqual(model.cooking?.timers[0].length, 7 * 60)
    }

    /// The main button of the step that shows now was something else a moment ago.
    func testATapRightAfterAnotherStepShowsDoesntCount() {
        model.resume(for: me)
        model.begin(cooking([step(30, free: true), step(5, during: 1), step(5)]))
        wait()
        model.startTimer(0)
        wait()
        model.show(1)
        now += 0.2
        model.finish(1)
        XCTAssertEqual(model.cooking?.done, [], "From a pill to the step")
        model.show(0)
        wait()
        model.stopTimer(0)
        now += 0.2
        model.startTimer(0)
        XCTAssertEqual(model.cooking?.timers, [], "Stop, then Start where It's done was")
        wait()
        model.startTimer(0)
        XCTAssertEqual(model.cooking?.timers.count, 1)
    }

    func testTheEndNeedsATapOfItsOwn() {
        model.resume(for: me)
        model.begin(cooking([step(5)]))
        wait()
        model.finish(0)
        XCTAssertFalse(model.isSettled)
        wait(1)
        XCTAssertTrue(model.isSettled)
    }

    // MARK: Looking

    func testLookingAtADoneStepChangesNothing() {
        model.resume(for: me)
        model.begin(cooking([step(5), step(5), step(5)]))
        XCTAssertNil(model.neighbour(-1))
        XCTAssertNil(model.neighbour(1), "The next one isn't possible yet")
        wait()
        model.finish(0)
        let before = model.cooking
        XCTAssertEqual(model.neighbour(-1), 0)
        model.show(0)
        XCTAssertEqual(model.shown, 0)
        XCTAssertEqual(model.cooking, before)
        XCTAssertEqual(model.neighbour(1), 1)
        model.show(2)
        XCTAssertEqual(model.shown, 0, "Not possible yet")
        model.backToOpen()
        XCTAssertEqual(model.shown, 1)
        model.show(0)
        model.show(1)
        XCTAssertEqual(model.shown, 1)
        XCTAssertNil(model.looking)
    }

    // MARK: The recipe meanwhile

    private func home(_ allergies: [UUID: [String]] = [:]) -> HouseholdInfo {
        HouseholdInfo(
            id: me.household, name: "P",
            members: [ana, mihai].map { id in
                HouseholdMember(userID: id, displayName: id == ana ? "Ana" : "Mihai", role: .member, needs: MemberNeeds(allergies: allergies[id] ?? []))
            }, currentUserID: ana)
    }

    private static func allergies(_ home: HouseholdInfo) -> [UUID: [String]] {
        Dictionary(uniqueKeysWithValues: home.members.map { ($0.userID, $0.needs.allergies) })
    }

    private var roast = FakeRecipeService.recipe("Roast")

    /// The roast for these members, begun from the recipe or a meal.
    private func begin(_ checks: [MemberCheck], in home: HouseholdInfo, for meal: OpenMeal? = nil) async {
        roast.variants[0].current.checks = checks
        fakeRecipes.saved = [roast]
        recipes.members = { home.memberIDs }
        recipes.allergies = { Self.allergies(home) }
        await recipes.load()
        model.resume(for: CookingModel.Owner(user: home.currentUserID, household: home.id))
        model.begin(Cooking(roast, roast.variants[0], for: meal, recipes, plan, in: home, now: now))
    }

    private func notices(in home: HouseholdInfo) -> [String] { model.cooking?.check(recipes, plan, in: home).notices.map(\.text) ?? [] }

    func testTimesComeFromTheSameVersionOnly() async {
        await begin([], in: home())
        XCTAssertNil(model.cooking?.times)
        var newer = roast
        newer.variants[0].current = FakeRecipeService.recipe("Other").variants[0].current
        newer.variants[0].current.times = RecipeTimes(totalMinutes: 5, handsOnMinutes: 5, steps: [step(5)])
        fakeRecipes.saved = [newer]
        await recipes.load()
        let before = model.cooking
        model.recipesChanged(recipes)
        XCTAssertEqual(model.cooking, before, "Someone changed the recipe")
        roast.variants[0].current.times = RecipeTimes(totalMinutes: 7, handsOnMinutes: 7, steps: [step(7)])
        fakeRecipes.saved = [roast]
        await recipes.load()
        model.recipesChanged(recipes)
        XCTAssertEqual(model.cooking?.times?.steps, [step(7)])
        XCTAssertEqual(reopened(model.owner).cooking?.times?.steps, [step(7)])
    }

    // MARK: Allergies

    func testTheWarningsComeAlongAndOutliveTheRecipe() async {
        let home = home([mihai: ["nuts"]])
        await begin([FakeRecipeService.nuts(mihai)], in: home)
        let before = notices(in: home)
        XCTAssertEqual(before, ["Mihai: nuts"])
        fakeRecipes.saved = []
        await recipes.load()
        model.recipesChanged(recipes)
        XCTAssertNil(recipes.current(of: model.cooking!))
        XCTAssertEqual(notices(in: home), before, "Deleted")
        let closed = reopened(model.owner)
        XCTAssertEqual(closed.cooking?.check(RecipesModel(service: fakeRecipes), plan, in: home).notices.map(\.text), before, "And the app closed")
        XCTAssertEqual(closed.cooking?.check(recipes, plan, in: home).notes(ingredient: 0), ["Mihai: allergic to nuts"])
        XCTAssertEqual(closed.cooking?.check(recipes, plan, in: nil).conflicts.count, 1, "Before the household is known")
    }

    /// The recipe is gone, so no server can look at it again.
    func testANewAllergyIsToBeChecked() async {
        await begin([FakeRecipeService.nuts(mihai)], in: home([mihai: ["nuts"]]))
        fakeRecipes.saved = []
        await recipes.load()
        XCTAssertEqual(notices(in: home([mihai: ["nuts", "kiwi"]])), ["Mihai: nuts", "check: kiwi (Mihai)"])
        XCTAssertEqual(notices(in: home([mihai: ["nuts"], ana: ["fish"]])), ["Mihai: nuts", "check: fish (Ana)"], "Someone without a check")
        XCTAssertEqual(notices(in: home([mihai: ["nuts"]])), ["Mihai: nuts"])
    }

    /// The cooking screen hears of the new allergy before anyone tells the recipes, and no load came after it.
    func testANewAllergyIsNeverKeptAsChecked() async {
        await begin([FakeRecipeService.nuts(mihai)], in: home([mihai: ["nuts"]]))
        let newer = home([mihai: ["nuts", "kiwi"]])
        recipes.allergies = { Self.allergies(newer) }
        model.recipesChanged(recipes)
        XCTAssertEqual(model.cooking?.safety.allergies[mihai], ["nuts"], "What the server checked it for")
        XCTAssertEqual(notices(in: newer), ["Mihai: nuts", "check: kiwi (Mihai)"], "Although nobody has said yet that the recipes are outdated")
        recipes.allergiesChanged()
        model.recipesChanged(recipes)
        XCTAssertEqual(model.cooking?.safety.allergies[mihai], ["nuts"])
        fakeRecipes.saved = []
        await recipes.load()
        model.recipesChanged(recipes)
        XCTAssertEqual(notices(in: newer), ["Mihai: nuts", "check: kiwi (Mihai)"], "Deleted before anyone checked it for kiwi")
        fakeRecipes.saved = [roast]
        await recipes.load()
        model.recipesChanged(recipes)
        XCTAssertEqual(notices(in: newer), ["Mihai: nuts"], "The server knows of the kiwi, and there is none in it")
        XCTAssertEqual(reopened(model.owner).cooking?.safety.allergies[mihai], ["nuts", "kiwi"])
    }

    /// It becomes known while the answer is on its way.
    func testALoadCountsForWhatWasKnownWhenItBegan() async {
        await begin([FakeRecipeService.nuts(mihai)], in: home([mihai: ["nuts"]]))
        let newer = home([mihai: ["nuts", "kiwi"]]), recipes = recipes
        fakeRecipes.whileWaiting = { await MainActor.run { recipes.allergies = { Self.allergies(newer) } } }
        await recipes.load()
        model.recipesChanged(recipes)
        XCTAssertEqual(notices(in: newer), ["Mihai: nuts", "check: kiwi (Mihai)"])
        fakeRecipes.whileWaiting = nil
        await recipes.load()
        XCTAssertEqual(notices(in: newer), ["Mihai: nuts"])
    }

    /// The recipe is deleted before the cooking screen has heard anything of the recipes.
    func testCookingBeginsWithWhatTheRecipeWasCheckedFor() async {
        let before = home([mihai: ["nuts", "kiwi"]]), newer = home([mihai: ["nuts", "kiwi", "fish"]])
        for home in [before, newer] {
            await begin([FakeRecipeService.nuts(mihai)], in: before)
            model.stop()
            model.begin(Cooking(roast, roast.variants[0], recipes, plan, in: home, now: now))
            fakeRecipes.saved = []
            await recipes.load()
            XCTAssertEqual(notices(in: home), home == before ? ["Mihai: nuts"] : ["Mihai: nuts", "check: fish (Mihai)"])
        }
    }

    func testBegunBeforeAnyoneKnowsTheAllergiesNothingCountsAsChecked() async {
        let home = home([mihai: ["nuts", "kiwi"]])
        roast.variants[0].current.checks = [FakeRecipeService.nuts(mihai)]
        fakeRecipes.saved = [roast]
        recipes.members = { home.memberIDs }
        recipes.allergies = { nil }
        await recipes.load()
        XCTAssertNil(recipes.checkedFor)
        model.resume(for: CookingModel.Owner(user: home.currentUserID, household: home.id))
        model.begin(Cooking(roast, roast.variants[0], recipes, plan, in: home, now: now))
        XCTAssertEqual(notices(in: home), ["Mihai: nuts", "check: kiwi (Mihai)"])
        model.recipesChanged(recipes)
        XCTAssertEqual(notices(in: home), ["Mihai: nuts", "check: kiwi (Mihai)"])
    }

    func testANewCheckOfTheSameVersionReplacesTheOld() async {
        let home = home([mihai: ["nuts"]])
        await begin([], in: home)
        roast.variants[0].current.checks = [FakeRecipeService.nuts(mihai)]
        fakeRecipes.saved = [roast]
        await recipes.load()
        XCTAssertEqual(notices(in: home), ["Mihai: nuts"])
        model.recipesChanged(recipes)
        XCTAssertEqual(reopened(model.owner).cooking?.safety.checks, [FakeRecipeService.nuts(mihai)])
    }

    private var dinner: MealPlace { MealPlace(day: Day(now), meal: .dinner) }

    private func planned(leavingOut away: Set<UUID>) async -> OpenMeal {
        fakePlan.saved = [PlannedMeal(id: UUID(), place: dinner, variantID: roast.variants[0].id, servings: 2, leftOut: away)]
        await plan.load()
        return plan.opened(plan.meals[0], roast.variants[0])
    }

    func testWhomThePlanCountsAgainIsWarnedAbout() async {
        let home = home([mihai: ["nuts"]])
        now = Date()
        let open = await planned(leavingOut: [mihai])
        XCTAssertEqual(plan.meals[0].leftOut, [mihai])
        await begin([FakeRecipeService.nuts(mihai)], in: home, for: open)
        XCTAssertEqual(notices(in: home), [])
        XCTAssertEqual(model.cooking?.meal?.id, plan.meals[0].id)
        fakePlan.saved[0].leftOut = []
        await plan.load()
        XCTAssertEqual(notices(in: home), ["Mihai: nuts"])
        fakePlan.saved = []
        await plan.load()
        XCTAssertEqual(notices(in: home), ["Mihai: nuts"], "The meal is gone: nobody says any more that Mihai doesn't eat")
    }

    func testTappedNotEatingStays() async {
        let home = home([mihai: ["nuts"]])
        now = Date()
        var open = await planned(leavingOut: [])
        open.leaveOut(mihai)
        await begin([FakeRecipeService.nuts(mihai)], in: home, for: open)
        XCTAssertEqual(notices(in: home), [])
        fakePlan.saved = []
        await plan.load()
        XCTAssertEqual(notices(in: home), [], "Said here, for this meal")
    }

    /// Dan isn't eating, and nothing names Mihai any more but the check that came along.
    func testSomeoneOnlyTheCheckNamesCounts() async {
        let home = home([mihai: ["nuts"]]), dan = UUID()
        now = Date()
        var open = await planned(leavingOut: [])
        open.leaveOut(dan)
        await begin([FakeRecipeService.nuts(mihai)], in: home, for: open)
        fakeRecipes.saved = []
        recipes.members = { [self.ana, dan] }
        await recipes.load()
        XCTAssertFalse(recipes.knownPeople.contains(mihai))
        XCTAssertEqual(notices(in: home), ["Mihai: nuts"])
    }

    func testKeepApartStaysWhenThePlanCantSayAnyMore() async {
        let home = home([mihai: ["nuts"]]), roastForAna = roast.variants[0].id
        let stew = FakeRecipeService.recipe("Stew")
        now = Date()
        roast.variants[0].current.checks = [FakeRecipeService.nuts(mihai)]
        fakeRecipes.saved = [roast, stew]
        recipes.members = { home.memberIDs }
        await recipes.load()
        fakePlan.saved = [
            PlannedMeal(id: UUID(), place: dinner, variantID: stew.variants[0].id, servings: 1),
            PlannedMeal(id: UUID(), place: dinner, dish: 1, forPeople: [ana], variantID: roastForAna, servings: 1),
        ]
        plan.members = { home.memberIDs }
        await plan.load()
        model.resume(for: CookingModel.Owner(user: home.currentUserID, household: home.id))
        let open = plan.opened(plan.meals.first { $0.variantID == roastForAna }!, roast.variants[0])
        model.begin(Cooking(roast, roast.variants[0], for: open, recipes, plan, in: home, now: now))
        func apart(_ plan: PlanModel) -> [String]? { model.cooking?.keepApart(recipes, plan, in: home).map(\.person) }
        XCTAssertEqual(apart(plan), ["Mihai"])
        XCTAssertEqual(apart(PlanModel(service: FakePlanService())), ["Mihai"], "The plan isn't here yet")
        fakePlan.saved = []
        await plan.load()
        XCTAssertEqual(apart(plan), ["Mihai"], "Out of the plan, still on the stove")
    }

    func testAWarningIsShortOnlyOnceItWasSeenInFull() async {
        let allergic = home([mihai: ["nuts"]])
        await begin([FakeRecipeService.nuts(mihai)], in: allergic)
        func warnings(_ home: HouseholdInfo) -> CookingWarnings { CookingWarnings(model.cooking!, recipes, plan, in: home) }
        XCTAssertTrue(warnings(allergic).isNew)
        wait()
        model.finish(0, seen: warnings(allergic).notices)
        XCTAssertFalse(warnings(allergic).isNew)
        XCTAssertEqual(warnings(allergic).notices, ["Mihai: nuts"], "Still there")
        XCTAssertTrue(warnings(home([mihai: ["nuts"], ana: ["fish"]])).isNew)
    }

    // MARK: The meal

    func testTheMealsTimeCounts() async throws {
        now = Date()
        roast.variants[0].current.times = RecipeTimes(totalMinutes: 30, handsOnMinutes: 30, steps: [step(30)])
        let open = await planned(leavingOut: [])
        fakePlan.saved[0].timing = MealTiming(ready: .at(TimeOfDay(minutes: 19 * 60)))
        await plan.load()
        fakeRecipes.saved = [roast]
        await recipes.load()
        func cooking(at time: Date, readyBy: Date? = nil) -> Cooking {
            Cooking(roast, roast.variants[0], for: open, readyBy: readyBy, recipes, plan, in: home(), now: time)
        }
        let seven = TimeOfDay(minutes: 19 * 60).on(dinner.day)
        XCTAssertEqual(cooking(at: seven).readyBy, seven)
        XCTAssertEqual(CookingActivity(cooking(at: seven)).cover, 2, "The recipe's colour goes along to the Lock Screen")
        XCTAssertEqual(cooking(at: seven.addingTimeInterval(3600)).readyBy, seven, "Late")
        XCTAssertNil(cooking(at: seven.addingTimeInterval(20 * 3600)).readyBy, "The next day")
        XCTAssertNil(cooking(at: seven, readyBy: seven.addingTimeInterval(-13 * 3600)).readyBy, "Long gone")
        XCTAssertEqual(cooking(at: seven, readyBy: seven.addingTimeInterval(600)).readyBy, seven.addingTimeInterval(600), "Picked just now")
        XCTAssertEqual(cooking(at: seven).servings, 2, "As planned")
        fakePlan.saved[0].isCooked = true
        await plan.load()
        XCTAssertNil(cooking(at: seven).readyBy, "Cooked already")
        XCTAssertEqual(cooking(at: seven).target, .dish(Cooking.Meal(plan.meals[0])), "And it marks no other")
    }

    // MARK: Cooked it

    private let spinach = PantryItem(id: UUID(), name: "Spanac", amount: .quantity(900, .g), expiresOn: nil, isEstimated: false)
    private var spinachLeft: PantryAmount? { fakePantry.saved.first?.amount }

    /// At the end, with 500 g of spinach to subtract and the meal to mark.
    private func atTheEnd() async -> CookedModel? {
        now = Date()
        fakePantry.saved = [spinach]
        await pantry.load()
        let open = await planned(leavingOut: [])
        roast.variants[0].current.checks = []
        await begin([], in: home(), for: open)
        model.stop()
        var whole = Cooking(roast, roast.variants[0], for: open, recipes, plan, in: home(), now: now)
        whole = Cooking(
            user: whole.user, household: whole.household, recipe: whole.recipe, variant: whole.variant, version: whole.version, title: "Roast",
            content: whole.content, times: nil, servings: 4, meal: whole.meal, now: now)
        model.begin(whole)
        wait()
        model.finish(0)
        XCTAssertEqual(model.cooking?.isFinished, true)
        return model.cookedModel()
    }

    func testCookedItSubtractsOnceAndMarksTheMeal() async throws {
        let ended = await atTheEnd(), cooked = try XCTUnwrap(ended)
        XCTAssertEqual(cooked.taken(in: pantry.items).map(\.before), [.quantity(900, .g)])
        XCTAssertEqual(cooked.taken(in: pantry.items).map(\.left), [.quantity(400, .g)])
        async let first = cooked.save(roast.variants[0].id, in: pantry, plan: plan)
        async let second = cooked.save(roast.variants[0].id, in: pantry, plan: plan)
        let saved = await [first, second].compactMap(\.self)
        XCTAssertEqual(saved.count, 1, "A double tap")
        XCTAssertEqual(spinachLeft, .quantity(400, .g))
        XCTAssertTrue(plan.meals[0].isCooked)
        XCTAssertEqual(fakePlan.cookings.map(\.servings), [4], "What was really cooked")
    }

    /// The answer got lost, and the app was closed before anyone tried again.
    func testAClosedAppDoesntSubtractTwice() async throws {
        let ended = await atTheEnd(), cooked = try XCTUnwrap(ended)
        (fakePantry.changeError, fakePantry.losesAnswers) = (URLError(.networkConnectionLost), true)
        let failed = await cooked.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertNil(failed)
        XCTAssertEqual(spinachLeft, .quantity(400, .g), "It was saved")
        fakePantry.changeError = nil
        let again = reopened(model.owner), newPantry = PantryModel(service: fakePantry)
        await newPantry.load()
        XCTAssertEqual(again.cooking?.isFinished, true)
        let second = try XCTUnwrap(again.cookedModel())
        XCTAssertEqual(second.taken(in: newPantry.items).map(\.before), [.quantity(900, .g)], "As it was before")
        let saved = await second.save(roast.variants[0].id, in: newPantry, plan: plan)
        XCTAssertEqual(saved?.batch, fakePantry.batches[0])
        XCTAssertEqual(spinachLeft, .quantity(400, .g))
        XCTAssertTrue(plan.meals[0].isCooked)
    }

    /// Closed while the first try was still waiting for its answer.
    func testWhatIsSentIsWrittenDownFirst() async throws {
        let ended = await atTheEnd(), cooked = try XCTUnwrap(ended)
        let whileSending = Counter()
        fakePantry.whileWaiting = { [self] in
            await MainActor.run { if reopened(model.owner).cooking?.kept != nil { _ = whileSending.next() } }
        }
        _ = await cooked.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertGreaterThan(whileSending.count, 0)
    }

    /// The pantry is done, and only the mark is missing.
    func testAClosedAppMarksTheSameMeal() async throws {
        let ended = await atTheEnd(), cooked = try XCTUnwrap(ended)
        fakePlan.cookedError = URLError(.timedOut)
        let first = await cooked.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertEqual(first?.isUnmarked, true)
        fakePlan.cookedError = nil
        let second = try XCTUnwrap(reopened(model.owner).cookedModel())
        let saved = await second.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertEqual(saved?.planned, plan.meals[0].id)
        XCTAssertEqual(spinachLeft, .quantity(400, .g))
    }

    func testTheSameModelUntilItIsOver() async throws {
        let ended = await atTheEnd(), cooked = try XCTUnwrap(ended)
        cooked.servings = 6
        XCTAssertTrue(model.cookedModel() === cooked)
        model.stop()
        XCTAssertNil(model.cookedModel())
        XCTAssertNil(reopened(model.owner).cooking)
        cooked.servings = 5
        XCTAssertNil(model.cooking, "An answer that comes late brings nothing back")
    }

    /// Tonight's and tomorrow's dinner are the same recipe. Tonight's is ready.
    private func atTheEndOfTwo() async throws -> (model: CookedModel, tomorrow: PlannedMeal.ID) {
        let ended = await atTheEnd(), cooked = try XCTUnwrap(ended)
        let next = PlannedMeal(
            id: UUID(), place: MealPlace(day: dinner.day.adding(days: 1), meal: .dinner), variantID: roast.variants[0].id, servings: 2)
        fakePlan.saved.append(next)
        await plan.load()
        return (cooked, next.id)
    }
    private func isCooked(_ id: PlannedMeal.ID) -> Bool? { fakePlan.saved.first { $0.id == id }?.isCooked }

    func testCookedBySomeoneElseMeanwhileMarksNothing() async throws {
        let (cooked, tomorrow) = try await atTheEndOfTwo()
        fakePlan.saved[0].isCooked = true
        await plan.load()
        XCTAssertFalse(cooked.marksMeal(roast.variants[0].id, in: plan))
        let saved = await cooked.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertEqual(saved?.count, 1)
        XCTAssertNil(saved?.planned)
        XCTAssertEqual(isCooked(tomorrow), false)
        XCTAssertTrue(fakePlan.cookings.isEmpty)
    }

    func testDoneAfterMidnightMarksLastNightsMeal() async throws {
        let (cooked, tomorrow) = try await atTheEndOfTwo()
        let tonight = try XCTUnwrap(model.cooking?.meal?.id)
        await plan.load(today: dinner.day.adding(days: 1))
        XCTAssertEqual(plan.meals.map(\.id), [tomorrow])
        let saved = await cooked.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertEqual(saved?.planned, tonight)
        XCTAssertEqual(isCooked(tonight), true)
        XCTAssertEqual(isCooked(tomorrow), false)
    }

    func testAMealThatWasRemovedIsNoFailure() async throws {
        let (cooked, tomorrow) = try await atTheEndOfTwo()
        fakePlan.saved.removeFirst()
        await plan.load()
        let saved = await cooked.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertEqual(saved?.count, 1)
        XCTAssertEqual(saved?.isUnmarked, false, "There is nothing to mark")
        XCTAssertNil(saved?.planned)
        XCTAssertEqual(isCooked(tomorrow), false)
        fakePantry.saved = []
        await pantry.load()
        let target = try XCTUnwrap(model.cooking?.target), next = CookedModel(roast.variants[0].current.content, servings: 4, for: target)
        let nothing = await next.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertEqual(nothing, CookedModel.Outcome(), "Nothing to subtract either: cooking still ends")
    }

    /// Someone picked it again just now, which this phone hasn't heard of.
    func testAMealSavedAnewIsMarkedUnderItsNewId() async throws {
        let (cooked, tomorrow) = try await atTheEndOfTwo()
        let new = PlannedMeal(id: UUID(), place: dinner, variantID: roast.variants[0].id, servings: 2)
        fakePlan.saved[0] = new
        let saved = await cooked.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertEqual(saved?.planned, new.id)
        XCTAssertEqual(isCooked(new.id), true)
        XCTAssertEqual(isCooked(tomorrow), false)
    }

    /// Someone else marked last night's, for 3. This phone reads the plan from today on.
    func testMarkedBySomeoneElseBeforeMidnightStaysTheirs() async throws {
        let (cooked, tomorrow) = try await atTheEndOfTwo()
        (fakePlan.saved[0].isCooked, fakePlan.saved[0].cookedServings) = (true, 3)
        await plan.load(today: dinner.day.adding(days: 1))
        let outcome = await cooked.save(roast.variants[0].id, in: pantry, plan: plan), saved = try XCTUnwrap(outcome)
        XCTAssertNil(saved.planned)
        XCTAssertFalse(saved.isUnmarked)
        XCTAssertEqual(fakePlan.saved[0].cookedServings, 3)
        let left = await saved.undone(in: pantry, plan)
        XCTAssertNil(left)
        XCTAssertEqual(fakePlan.saved[0].isCooked, true)
        XCTAssertEqual(isCooked(tomorrow), false)
    }

    func testNothingIsSubtractedAsLongAsNobodyCanSayWhatToMark() async throws {
        let (cooked, _) = try await atTheEndOfTwo()
        await plan.load(today: dinner.day.adding(days: 1))
        fakePlan.loadError = URLError(.timedOut)
        let failed = await cooked.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertNil(failed)
        XCTAssertEqual(spinachLeft, .quantity(900, .g))
        fakePlan.loadError = nil
        let saved = await cooked.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertNotNil(saved?.planned)
    }

    // MARK: On the stove

    /// Cooking is put aside, and "Cooked it" is tapped on the recipe's page.
    func testCookedItOnTheRecipeIsTheSameAsAtTheEnd() async throws {
        let ended = await atTheEnd(), atTheEnd = try XCTUnwrap(ended)
        model.putAside()
        let page = plan.opened(plan.meals[0], roast.variants[0]), target = plan.target(of: page, showing: roast.variants[0].id)
        XCTAssertTrue(model.isOnStove(roast.variants[0].id, for: target))
        let sheet = try XCTUnwrap(model.cookedModel())
        XCTAssertTrue(sheet === atTheEnd)
        // The answer gets lost, they close the sheet and go on at the end of cooking.
        (fakePantry.changeError, fakePantry.losesAnswers) = (URLError(.networkConnectionLost), true)
        let lost = await sheet.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertNil(lost)
        fakePantry.changeError = nil
        model.comeBack()
        let saved = await model.cookedModel()?.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertNotNil(saved)
        XCTAssertEqual(spinachLeft, .quantity(400, .g), "Once")
        XCTAssertTrue(try model.end(XCTUnwrap(model.cooking?.id)))
        XCTAssertFalse(model.isOnStove(roast.variants[0].id, for: target), "From now on it is another time")
    }

    func testWhichPageIsAboutTheStove() async {
        now = Date()
        let variant = roast.variants[0], other = UUID()
        var ana = meal(0), lunch = meal(0)
        ana = PlannedMeal(id: UUID(), place: ana.place, dish: 1, forPeople: [self.ana], variantID: variant.id, servings: 1)
        lunch = PlannedMeal(id: UUID(), place: MealPlace(day: dinner.day, meal: .lunch), variantID: variant.id, servings: 2)
        (lunch.timing, ana.timing) = (MealTiming(ready: .at(TimeOfDay(minutes: 0))), MealTiming(ready: .at(TimeOfDay(now))))
        var tonight = meal(0)
        tonight.timing = ana.timing
        await roastPlanned([lunch, tonight, ana, meal(1)])
        func onStove(_ page: CookedTarget) -> Bool { model.isOnStove(variant.id, for: page) }
        let dishes = plan.meals.map { CookedTarget.dish(Cooking.Meal($0)) }
        // Begun from Recipes: any page is about it.
        XCTAssertEqual(dishes.map(onStove), [true, true, true, true])
        XCTAssertTrue(onStove(.recipe(on: dinner.day)))
        XCTAssertTrue(onStove(.nothing))
        XCTAssertFalse(model.isOnStove(other, for: .recipe(on: dinner.day)), "Another recipe")
        model.stop()
        model.begin(Cooking(roast, variant, for: plan.opened(plan.meals[2], variant), recipes, plan, in: home(), now: now))
        XCTAssertEqual(dishes.map(onStove), [false, false, true, false], "Ana's own")
        XCTAssertTrue(onStove(.recipe(on: dinner.day)), "No meal says that it is another pot")
        // Saved again under another id, it is still hers.
        XCTAssertTrue(onStove(.dish(Cooking.Meal(id: UUID(), place: dinner, people: [self.ana]))))
        XCTAssertFalse(onStove(.dish(Cooking.Meal(id: UUID(), place: MealPlace(day: dinner.day, meal: .lunch), people: [self.ana]))), "Her lunch")
        // Opened from a meal that has something else: no meal's either.
        model.stop()
        model.begin(Cooking(roast, variant, for: OpenMeal(planned: 2, of: variant), recipes, plan, in: home(), now: now))
        XCTAssertEqual(model.cooking?.target, .nothing)
        XCTAssertEqual(dishes.map(onStove), [true, true, true, true])
        model.stop()
        XCTAssertFalse(onStove(.recipe(on: dinner.day)))
    }

    /// × while it saves, then "Cooked it" on the recipe's page: the sheet has the same one, and is still open when it is saved.
    func testASheetOpenedWhileItSavesSubtractsNothingMore() async throws {
        let ended = await atTheEnd(), atTheEnd = try XCTUnwrap(ended), id = try XCTUnwrap(model.cooking?.id)
        model.putAside()
        let sheet = try XCTUnwrap(model.cookedModel()), first = await atTheEnd.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertNotNil(first)
        XCTAssertTrue(sheet.isSaved)
        await pantry.load()
        let second = await sheet.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertNil(second)
        XCTAssertEqual(spinachLeft, .quantity(400, .g), "Once")
        XCTAssertTrue(model.end(id))
        let third = await sheet.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertNil(third)
        XCTAssertEqual(spinachLeft, .quantity(400, .g), "Once")
    }

    func testStopWaitsForTheAnswer() async throws {
        let ended = await atTheEnd(), cooked = try XCTUnwrap(ended), model = model, pantry = pantry, plan = plan
        let whileSaving = Counter()
        fakePantry.whileWaiting = {
            await MainActor.run {
                _ = whileSaving.next()
                model.giveUp(pantry, plan, ToastCenter())
                XCTAssertNotNil(model.cooking)
            }
        }
        _ = await cooked.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertGreaterThan(whileSaving.count, 0)
        model.giveUp(pantry, plan, ToastCenter())
        XCTAssertNil(model.cooking)
        XCTAssertEqual(spinachLeft, .quantity(400, .g))
    }

    func testTheBarSaysThatItWasntSaved() async throws {
        let ended = await atTheEnd(), cooked = try XCTUnwrap(ended)
        model.putAside()
        XCTAssertFalse(model.saveFailed)
        fakePantry.changeError = URLError(.timedOut)
        _ = await cooked.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertTrue(model.saveFailed)
        XCTAssertEqual(CookingText.aside(model.cooking!, at: now, saveFailed: true), "Couldn't save it")
        fakePantry.changeError = nil
        _ = await cooked.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertFalse(model.saveFailed)
    }

    // MARK: Which meal

    /// The same recipe for lunch and for dinner.
    func testFromRecipesTheMealNearestToNowIsMarked() async {
        now = Date()
        let minute = TimeOfDay(now).minutes, far = TimeOfDay(minutes: minute < 720 ? 1439 : 0)
        for way in Way.allCases {
            for isLunch in [true, false] {
                var lunch = PlannedMeal(id: UUID(), place: MealPlace(day: dinner.day, meal: .lunch), variantID: roast.variants[0].id, servings: 2), late = meal(0)
                lunch.timing = MealTiming(ready: .at(isLunch ? TimeOfDay(now) : far))
                late.timing = MealTiming(ready: .at(isLunch ? far : TimeOfDay(now)))
                await roastPlanned([lunch, late])
                _ = await cookedIt(way, nil)
                XCTAssertEqual(fakePlan.saved.map(\.isCooked), [isLunch, !isLunch], "\(way)")
            }
        }
    }

    /// Lunch and dinner by the household's own times, which make dinner the nearer one.
    func testThePlanCountsWithTheUsualTimes() async {
        now = Date()
        let minute = TimeOfDay(now).minutes, far = TimeOfDay(minutes: minute < 720 ? 1439 : 0)
        for (nearest, usual) in [(Meal.lunch, [Meal.lunch: TimeOfDay(now), .dinner: far]), (.dinner, [.lunch: far, .dinner: TimeOfDay(now)])] {
            await roastPlanned([PlannedMeal(id: UUID(), place: MealPlace(day: dinner.day, meal: .lunch), variantID: roast.variants[0].id, servings: 2), meal(0)])
            plan.usualTimes = { usual }
            XCTAssertEqual(plan.dish(for: .recipe(on: dinner.day), roast.variants[0].id, now: now)?.place.meal, nearest)
        }
    }

    func testNearestByTheUsualTimes() {
        let variant = UUID(), target = CookedTarget.recipe(on: dinner.day)
        func dish(_ meal: Meal, _ ready: ReadyTime = .usual) -> PlannedMeal {
            PlannedMeal(id: UUID(), place: MealPlace(day: dinner.day, meal: meal), variantID: variant, servings: 2, timing: MealTiming(ready: ready))
        }
        func found(_ meals: [PlannedMeal], at hour: Double, _ usual: [Meal: TimeOfDay] = [:]) -> Meal? {
            target.find(variant, in: meals, now: TimeOfDay(minutes: 0).on(dinner.day).addingTimeInterval(hour * 3600), usual: usual)?.place.meal
        }
        let both = [dish(.lunch), dish(.dinner)]
        XCTAssertEqual(found(both, at: 12), .lunch)
        XCTAssertEqual(found(both, at: 18), .dinner)
        XCTAssertEqual(found(both, at: 24.5), .dinner, "After midnight")
        XCTAssertEqual(found(both, at: 15.5), .lunch, "13:00 and 19:00, as long as the household has no times")
        XCTAssertEqual(found(both, at: 15.5, [.dinner: TimeOfDay(minutes: 17 * 60)]), .dinner)
        XCTAssertEqual(found([dish(.lunch, .never), dish(.dinner, .at(TimeOfDay(minutes: 15 * 60)))], at: 13.5), .lunch)
    }

    private enum Way: CaseIterable { case sheet, cookingMode }

    /// "Cooked it", all the way from the page: `open` is nil from Recipes.
    private func cookedIt(_ way: Way, _ open: OpenMeal?) async -> CookedModel.Outcome? {
        let variant = roast.variants[0]
        switch way {
        case .sheet:
            let target = open.map { plan.target(of: $0, showing: variant.id) } ?? .recipe(on: Day())
            return await CookedModel(variant.current.content, servings: 2, for: target).save(variant.id, in: pantry, plan: plan)
        case .cookingMode:
            model.stop()
            model.begin(Cooking(roast, variant, for: open, recipes, plan, in: home(), now: now))
            return await model.cookedModel()?.save(variant.id, in: pantry, plan: plan)
        }
    }

    private func meal(_ days: Int, isCooked: Bool = false) -> PlannedMeal {
        var meal = PlannedMeal(id: UUID(), place: MealPlace(day: dinner.day.adding(days: days), meal: .dinner), variantID: roast.variants[0].id, servings: 2)
        meal.isCooked = isCooked
        return meal
    }

    private func roastPlanned(_ meals: [PlannedMeal]) async {
        fakePlan.saved = meals
        await begin([], in: home())
        await plan.load()
    }

    func testTonightsIsMarkedAlreadySoTomorrowsIsnt() async {
        now = Date()
        for way in Way.allCases {
            await roastPlanned([meal(0, isCooked: true), meal(1)])
            let saved = await cookedIt(way, plan.opened(plan.meals[0], roast.variants[0]))
            XCTAssertEqual(saved, CookedModel.Outcome(), "\(way)")
            XCTAssertEqual(fakePlan.saved.map(\.isCooked), [true, false], "\(way)")
        }
        XCTAssertTrue(fakePlan.cookings.isEmpty)
    }

    func testFromRecipesOnlyTodaysIsMarked() async {
        now = Date()
        for way in Way.allCases {
            await roastPlanned([meal(1)])
            var saved = await cookedIt(way, nil)
            XCTAssertEqual(saved, CookedModel.Outcome(), "\(way)")
            XCTAssertEqual(fakePlan.saved.map(\.isCooked), [false], "\(way)")
            await roastPlanned([meal(0, isCooked: true), meal(1)])
            saved = await cookedIt(way, nil)
            XCTAssertEqual(saved, CookedModel.Outcome(), "\(way), cooked today already")
            var lunch = PlannedMeal(id: UUID(), place: MealPlace(day: dinner.day, meal: .lunch), variantID: roast.variants[0].id, servings: 2)
            lunch.isCooked = true
            await roastPlanned([lunch, meal(0)])
            _ = await cookedIt(way, nil)
            XCTAssertEqual(fakePlan.saved.map(\.isCooked), [true, true], "\(way), at lunch already, now for dinner")
            await roastPlanned([meal(0), meal(1)])
            saved = await cookedIt(way, nil)
            XCTAssertEqual(saved?.planned, fakePlan.saved[0].id, "\(way)")
            XCTAssertEqual(fakePlan.saved.map(\.isCooked), [true, false], "\(way)")
        }
    }

    func testTomorrowsOpenedFromThePlanIsMarked() async {
        now = Date()
        for way in Way.allCases {
            await roastPlanned([meal(0), meal(1)])
            _ = await cookedIt(way, plan.opened(plan.meals[1], roast.variants[0]))
            XCTAssertEqual(fakePlan.saved.map(\.isCooked), [false, true], "\(way): cooked ahead")
        }
    }

    /// Begun yesterday evening from Recipes: that is its day.
    func testFromRecipesAcrossMidnight() async throws {
        now = Date().addingTimeInterval(-24 * 3600)
        await roastPlanned([meal(0), meal(1)])
        XCTAssertEqual(plan.meals.count, 1, "Yesterday's isn't read")
        model.stop()
        model.begin(Cooking(roast, roast.variants[0], recipes, plan, in: home(), now: now))
        XCTAssertEqual(model.cooking?.target, .recipe(on: dinner.day))
        let again = try XCTUnwrap(reopened(model.owner).cookedModel())
        _ = await again.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertEqual(fakePlan.saved.map(\.isCooked), [true, false])
    }

    func testCookedItWaitsForThePlan() async throws {
        _ = await atTheEnd()
        let new = PlannedMeal(id: UUID(), place: dinner, variantID: roast.variants[0].id, servings: 2)
        fakePlan.saved = [new]
        fakePlan.loadError = URLError(.timedOut)
        let again = try XCTUnwrap(reopened(model.owner).cookedModel()), plan = PlanModel(service: fakePlan, store: defaults)
        let failed = await again.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertNil(failed)
        XCTAssertTrue(again.didFail)
        XCTAssertEqual(spinachLeft, .quantity(900, .g))
        fakePlan.loadError = nil
        let saved = await again.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertEqual(saved?.planned, new.id)
    }

    /// Asked for from a reminder while "Cooked it" is on its way.
    func testNothingStopsACookingThatIsBeingSaved() async throws {
        let ended = await atTheEnd(), cooked = try XCTUnwrap(ended), first = try XCTUnwrap(model.cooking?.id)
        let pie = cooking(for: model.owner), model = model
        let whileSaving = Counter()
        fakePantry.whileWaiting = {
            await MainActor.run {
                guard whileSaving.next() == 1 else { return }
                model.begin(pie)
                XCTAssertTrue(model.isSaving)
                model.stopForWanted()
                XCTAssertEqual(model.cooking?.id, first)
            }
        }
        let saved = await cooked.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertNotNil(saved)
        XCTAssertGreaterThan(whileSaving.count, 0)
        XCTAssertTrue(model.end(first))
        XCTAssertEqual(model.cooking?.id, pie.id, "Its turn")
        XCTAssertNil(model.wanted)
        XCTAssertFalse(model.end(first), "Over already")
        XCTAssertEqual(model.cooking?.id, pie.id)
        XCTAssertTrue(model.end(pie.id))
        XCTAssertNil(model.cooking)
        XCTAssertNil(reopened(model.owner).cooking)
    }

    func testWhatWasPickedOutlivesTheApp() async throws {
        let ended = await atTheEnd(), cooked = try XCTUnwrap(ended)
        cooked.servings = 6
        var again = try XCTUnwrap(reopened(model.owner).cookedModel())
        XCTAssertEqual(again.servings, 6)
        cooked.skipped = [0]
        again = try XCTUnwrap(reopened(model.owner).cookedModel())
        XCTAssertEqual(again.servings, 6)
        XCTAssertEqual(again.skipped, [0])
        XCTAssertTrue(again.taken(in: pantry.items).isEmpty)
        cooked.skipped = []
        // Sent for 6, with no answer. The next try, after the app was closed, is the same one.
        (fakePantry.changeError, fakePantry.losesAnswers) = (URLError(.networkConnectionLost), true)
        _ = await cooked.save(roast.variants[0].id, in: pantry, plan: plan)
        let left = spinachLeft
        fakePantry.changeError = nil
        again = try XCTUnwrap(reopened(model.owner).cookedModel())
        XCTAssertEqual(again.servings, 6)
        XCTAssertEqual(again.skipped, [])
        _ = await again.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertEqual(spinachLeft, left)
        XCTAssertTrue(fakePantry.undone.isEmpty)
        XCTAssertEqual(fakePlan.cookings.last?.servings, 6)
    }

    func testALateAnswerOfAnotherCookingIsntKept() async throws {
        let ended = await atTheEnd(), old = try XCTUnwrap(ended)
        model.stop()
        model.begin(cooking(for: model.owner))
        let before = model.cooking
        old.servings = 7
        XCTAssertEqual(model.cooking, before)
        XCTAssertNil(model.cooking?.kept)
    }

    /// As the app wrote it on 2026-12-31, with every field it had, and one from a later version. Never change it: a new field
    /// that isn't optional fails here, and would lose what people have on the stove during an update.
    func testAFileOfTheFirstVersionIsRead() throws {
        let file = #"""
            {
              "id": "94E0233C-FC92-4FD4-BEBF-EE83DD57E5EF",
              "user": "31DDB0EA-2809-4268-B33D-4BEC137BA3DF",
              "household": "4EB94A95-5115-4FA9-BD23-4D7AE9E5129B",
              "recipe": "949F7EAA-D500-4504-8031-D16A17B39C31",
              "variant": "476C9E28-5E5D-446C-90F9-6A0013AF7AF5",
              "version": "C75893F0-254D-4807-874A-1D21DBB98B41",
              "title": "Chicken",
              "content": {"servings":4,"steps":["Text","Text","Text","Text"],"ingredients":[{"unit":"g","allergens":[],"product_id":"13DB4694-21ED-4669-83CE-8FEA324D4F76","quantity":500,"name":"Spanac"}],"total_minutes":30},
              "times": {"hands_on_minutes":25,"steps":[
                {"minutes":10,"hands_off":false,"name":"Season","cook_through":false,"uses":[]},{"minutes":80,"hands_off":true,"name":"Roast","cook_through":true,"uses":[]},{"minutes":15,"during":2,"name":"Salad","hands_off":false,"cook_through":false,"uses":[]},{"minutes":10,"hands_off":true,"name":"Rest","cook_through":false,"uses":[]}],"total_minutes":100},
              "servings": 4,
              "meal": {"id":"3F5EFCFF-72AD-474D-9A30-D7ABAA697857","place":{"meal":"dinner","day":"2026-12-31"}},
              "readyBy": 799999980,
              "safety": {"apart":[{"meal":"3F5EFCFF-72AD-474D-9A30-D7ABAA697857","dish":"The dish for Ana","person":"Mihai","isYou":false,"isConflict":true,"allergies":"nuts"}],
                "checks":[{"conflicts":[{"allergen":"nuts","text":"almonds","allergy":"nuts","ingredient":0}],"unchecked":["kiwi"],"user_id":"C84AF342-7711-4242-8F85-13FC8002165D"}]
                ,"away":["5D005096-847E-486C-A3B7-76AB7ACCBC27"],"awayInPlan":["5D005096-847E-486C-A3B7-76AB7ACCBC27"],"allergies":["C84AF342-7711-4242-8F85-13FC8002165D",["nuts","kiwi"]],"seen":["Mihai: nuts"]},
              "step": 1,
              "done": [0],
              "timers": [{"step":1,"length":4800,"endsAt":800004780}],
              "begun": {"0":799999980,"1":799999980},
              "finishedAt": 800005000,
              "saidItIsSilent": false,
              "kept": {"marking":"55527E5C-F8F0-4531-B3F2-3C025A93C779","skipped":[],"servings":6
                ,"sent":{"servings":6,"batch":"D9A9FE9D-F0B1-4238-B04D-2B4C09380841","skipped":[],
                "items":[{"id":"BAF4AE91-E961-4264-BF12-738A417372F8","stock":{"amount":{"quantity":{"_1":"g","_0":900}},"isEstimated":false},"name":"Spanac"}],
                "taken":[{"amount":{"quantity":{"_0":750,"_1":"g"}},"item":"BAF4AE91-E961-4264-BF12-738A417372F8"}]}},
              "later": {"added":"by a newer version"}
            }
            """#
        store.write("", to: "cooking.json")
        try Data(file.utf8).write(to: store.folder.appending(path: "cooking.json"))
        let owner = CookingModel.Owner(user: UUID(uuidString: "31DDB0EA-2809-4268-B33D-4BEC137BA3DF")!, household: UUID(uuidString: "4EB94A95-5115-4FA9-BD23-4D7AE9E5129B")!)
        let read = reopened(owner), cooking = try XCTUnwrap(read.cooking), allergic = UUID(uuidString: "C84AF342-7711-4242-8F85-13FC8002165D")!
        XCTAssertFalse(read.isAside)
        XCTAssertEqual(cooking.timers.map(\.step), [1])
        XCTAssertEqual(cooking.name(of: 1), "Roast")
        XCTAssertEqual(cooking.safety.allergies[allergic], ["nuts", "kiwi"])
        XCTAssertEqual(cooking.safety.checks.first?.conflicts.count, 1)
        XCTAssertEqual(cooking.safety.apart.count, 1)
        XCTAssertEqual(read.cookedModel()?.servings, 6)
        XCTAssertEqual(read.cookedModel()?.marksMeal(cooking.variant, in: plan), true)
    }

    func testThePlanSavedTheMealAnew() async throws {
        _ = await atTheEnd()
        let old = try XCTUnwrap(model.cooking?.meal?.id)
        fakePlan.saved = [PlannedMeal(id: UUID(), place: dinner, variantID: roast.variants[0].id, servings: 3)]
        await plan.load()
        func dish() -> PlannedMeal.ID? { model.cooking!.target.find(model.cooking!.variant, in: plan.meals)?.id }
        XCTAssertNotEqual(dish(), old)
        XCTAssertEqual(dish(), fakePlan.saved[0].id)
        fakePlan.saved = [PlannedMeal(id: UUID(), place: MealPlace(day: dinner.day.adding(days: 1), meal: .dinner), variantID: roast.variants[0].id, servings: 3)]
        await plan.load()
        XCTAssertNil(dish(), "Tomorrow's is another meal")
    }
}
