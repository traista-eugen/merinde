import XCTest
@testable import Merinde

/// Who has something else when the AI plans: the setup, what is remembered, and what is asked for.
@MainActor
final class EatsSeparatelyTests: XCTestCase {
    private let fake = FakePlanService(), store = UserDefaults(suiteName: UUID().uuidString)!
    private lazy var plan = model()
    private let ana = UUID(), mihai = UUID(), ioana = UUID(), dan = UUID()
    private var home: Set<UUID> = [], homeID = UUID(), gone: Set<UUID> = []
    private let tomorrow = Day().adding(days: 1)
    private var dinner: MealPlace { MealPlace(day: tomorrow, meal: .dinner) }
    private var lunch: MealPlace { MealPlace(day: tomorrow, meal: .lunch) }

    override func setUp() async throws {
        home = [ana, mihai, ioana, dan]
        fake.sample.members = home
    }

    /// As when the app starts again.
    private func model() -> PlanModel {
        let model = PlanModel(service: fake, store: store)
        model.members = { [unowned self] in home }
        model.gone = { [unowned self] in gone }
        model.household = { [unowned self] in (homeID, home) }
        return model
    }

    private func people(_ setup: EatsSeparately) -> [[UUID]] { setup.groups.map(\.people) }

    // MARK: The setup

    func testItStartsAtDinnerWithADishOfTheirOwn() {
        var setup = EatsSeparately()
        setup.add(ioana)
        XCTAssertEqual(setup.group(of: ioana)?.meals, [.dinner])
        XCTAssertNil(setup.group(of: mihai))
        setup.add(ioana)
        XCTAssertEqual(people(setup), [[ioana]])
    }

    func testAThirdPersonCanOnlyJoinOne() {
        var setup = EatsSeparately()
        for person in [ioana, mihai, dan] { setup.add(person) }
        XCTAssertEqual(people(setup), [[ioana, dan], [mihai]])
        XCTAssertFalse(setup.hasRoom(for: dan, at: .dinner))
        XCTAssertTrue(setup.hasRoom(for: ioana, at: .dinner), "Else she couldn't untick it")
        // At lunch there is room, so there they could have one.
        XCTAssertEqual(setup.firstRoom(for: dan), .lunch)
        setup.giveOwn(dan)
        XCTAssertEqual(people(setup), [[ioana], [mihai], [dan]])
        setup.toggle(.dinner, for: dan)
        XCTAssertEqual(setup.group(of: dan)?.meals, [.lunch], "No room at dinner")
        setup.toggle(.lunch, for: ioana)
        XCTAssertEqual(setup.group(of: ioana)?.meals, [.lunch, .dinner])
        setup.toggle(.lunch, for: mihai)
        XCTAssertEqual(setup.group(of: mihai)?.meals, [.dinner])
    }

    func testTheSameAsSomeoneWhoIsBackOnTheSharedDishIsTheSharedDish() {
        var setup = EatsSeparately()
        setup.add(ioana)
        setup.add(mihai)
        setup.join(mihai, ioana)
        XCTAssertEqual(people(setup), [[ioana, mihai]])
        setup.remove(ioana)
        XCTAssertEqual(setup, EatsSeparately())
        // But not the other way round.
        setup.add(ioana)
        setup.add(mihai)
        setup.join(mihai, ioana)
        setup.remove(mihai)
        XCTAssertEqual(people(setup), [[ioana]])
    }

    func testWhoeverHadTheSameComesAlong() {
        var setup = EatsSeparately()
        setup.add(ioana)
        setup.add(mihai)
        setup.add(dan)
        XCTAssertEqual(people(setup), [[ioana, dan], [mihai]])
        setup.join(ioana, dan)
        XCTAssertEqual(people(setup), [[ioana, dan], [mihai]], "They have the same already")
        setup.join(ioana, mihai)
        XCTAssertEqual(people(setup), [[mihai, ioana, dan]])
        setup.join(dan, ana)
        XCTAssertEqual(people(setup), [[mihai, ioana, dan]], "Ana has the shared dish")
    }

    /// Whatever is tapped, one after the other.
    func testNobodyIsInTwoGroupsAndNoMealHasTooManyDishes() {
        var random = Seeded(state: 1330), setup = EatsSeparately()
        let all = [ana, mihai, ioana, dan]
        var joined = 0, full = 0
        for step in 0..<2000 {
            let person = all.randomElement(using: &random)!, other = all.randomElement(using: &random)!
            switch Int.random(in: 0..<6, using: &random) {
            case 0, 1: setup.add(person)
            case 2: setup.remove(person)
            case 3: setup.giveOwn(person)
            case 4: setup.join(person, other)
            default: setup.toggle(Meal.planned.randomElement(using: &random)!, for: person)
            }
            let named = setup.groups.flatMap(\.people)
            XCTAssertEqual(named.count, Set(named).count, "In two groups after step \(step)")
            XCTAssertFalse(setup.groups.contains(where: \.people.isEmpty))
            for meal in Meal.planned {
                let own = setup.own(at: meal, for: home)
                XCTAssertLessThanOrEqual(own.count, 2, "Step \(step)")
                XCTAssertEqual(own.reduce(0) { $0 + $1.people.count }, own.reduce(into: Set()) { $0.formUnion($1.people) }.count)
                if own.count == 2 { full += 1 }
            }
            joined += setup.groups.contains { $0.people.count > 1 } ? 1 : 0
        }
        XCTAssertGreaterThan(joined, 100)
        XCTAssertGreaterThan(full, 100)
    }

    func testAWishIsAsLongAsTheServerTakes() {
        var setup = EatsSeparately()
        setup.add(ioana)
        setup.setWish(String(repeating: "👩‍🍳", count: 400), for: ioana)
        XCTAssertEqual(setup.groups[0].wish.unicodeScalars.count, 500)
        setup.setWish("  \n", for: ioana)
        XCTAssertEqual(setup.own(at: .dinner, for: home), [OwnWish(people: [ioana])])
        setup.setWish(" no meat ", for: ioana)
        XCTAssertEqual(setup.own(at: .dinner, for: home), [OwnWish(people: [ioana], wish: "no meat")])
        XCTAssertEqual(setup.own(at: .lunch, for: home), [])
    }

    // MARK: What is remembered

    private func remember() {
        plan.separate.add(ioana)
        plan.separate.setWish("no meat", for: ioana)
        plan.separate.add(mihai)
        plan.separate.join(mihai, ioana)
        plan.separate.add(dan)
    }

    func testItIsRememberedForTheHousehold() {
        remember()
        let before = plan.separate
        XCTAssertEqual(people(before), [[ioana, mihai], [dan]])
        plan = model()
        XCTAssertEqual(plan.separate, before)
        // In another household it says nothing, even with the same people.
        let old = homeID
        homeID = UUID()
        XCTAssertEqual(plan.separate, EatsSeparately())
        homeID = old
        XCTAssertEqual(plan.separate, before)
        homeID = UUID()
        plan.separate.add(ana)
        homeID = old
        XCTAssertEqual(plan.separate, EatsSeparately())
    }

    func testNothingIsKnownWithoutAHousehold() {
        remember()
        plan.household = { nil }
        XCTAssertEqual(plan.separate, EatsSeparately())
    }

    func testSigningOutForgetsIt() {
        remember()
        plan.setup.days = 5
        plan.reset()
        XCTAssertEqual(plan.separate, EatsSeparately())
        plan = model()
        XCTAssertEqual(plan.separate, EatsSeparately())
        XCTAssertEqual(plan.setup.days, 5, "The rest is about nobody")
    }

    func testWhoLeavesTakesTheirDishAlongAlsoWhenTheyComeBack() {
        remember()
        home.remove(ioana)
        gone = [ioana]
        // Before anyone was told.
        XCTAssertEqual(people(plan.separate), [[dan]], "Mihai had the same as her")
        XCTAssertEqual(plan.slot(dinner, leavingOut: []).own, [OwnWish(people: [dan])])
        plan.membersLeft()
        home.insert(ioana)
        gone = []
        XCTAssertEqual(people(plan.separate), [[dan]])
        plan = model()
        XCTAssertEqual(people(plan.separate), [[dan]])
    }

    func testWhoHadTheSameLeavesAlone() {
        remember()
        home.remove(mihai)
        plan.membersLeft()
        XCTAssertEqual(people(plan.separate), [[ioana], [dan]])
        XCTAssertEqual(plan.separate.groups[0].wish, "no meat")
    }

    // MARK: What is asked for

    func testWithoutAnyoneTheRequestIsAsBefore() async {
        XCTAssertEqual(plan.slot(dinner, leavingOut: [mihai]), MealSlot(dinner, leftOut: [mihai]))
        plan.separate.add(ioana)
        XCTAssertEqual(plan.slot(lunch, leavingOut: []), MealSlot(lunch), "She has the shared dish at lunch")
        plan.separate.toggle(.dinner, for: ioana)
        XCTAssertEqual(plan.slot(dinner, leavingOut: []), MealSlot(dinner), "At no meal")
        plan.separate.remove(ioana)
        XCTAssertEqual(plan.slot(dinner, leavingOut: []), MealSlot(dinner))
    }

    func testWhoIsntEatingHasNoDishOfTheirOwn() {
        remember()
        XCTAssertEqual(plan.slot(dinner, leavingOut: [ioana]).own, [OwnWish(people: [mihai], wish: "no meat"), OwnWish(people: [dan])])
        let slot = plan.slot(dinner, leavingOut: [ioana, mihai])
        XCTAssertEqual(slot.own, [OwnWish(people: [dan])])
        XCTAssertEqual(slot.leftOut, [ioana, mihai])
        XCTAssertEqual(people(plan.separate), [[ioana, mihai], [dan]], "Only this time")
    }

    func testEveryoneIsOnOneDishOrNotEating() {
        remember()
        plan.separate.join(ana, ioana)
        for away in [[], [ana], [ioana, mihai], [dan], [ana, mihai, ioana]] as [Set<UUID>] {
            for place in [dinner, lunch] {
                let slot = plan.slot(place, leavingOut: away)
                let own = slot.own.flatMap(\.people), sharing = home.subtracting(own).subtracting(slot.leftOut)
                XCTAssertEqual(own.count + sharing.count + slot.leftOut.count, home.count)
                XCTAssertTrue(slot.leftOut.isDisjoint(with: own))
            }
        }
    }

    func testTheSetupPlansEveryoneTheirDish() async {
        remember()
        plan.plan([plan.slot(dinner, leavingOut: []), plan.slot(lunch, leavingOut: [])])
        await plan.wait()
        XCTAssertEqual(fake.requests.map(\.slots), [[
            MealSlot(dinner, own: [OwnWish(people: [ioana, mihai], wish: "no meat"), OwnWish(people: [dan])]), MealSlot(lunch),
        ]])
    }

    private func planned(_ dishes: [Set<UUID>?], leftOut: Set<UUID> = []) async {
        fake.saved = dishes.enumerated().map {
            PlannedMeal(id: UUID(), place: dinner, dish: $0, forPeople: $1, variantID: UUID(), servings: 1, leftOut: $0 == 0 ? leftOut : [])
        }
        await plan.load()
    }

    func testPlanningAgainKeepsThePeopleOfTheMealAndAddsTheirWish() async {
        remember()
        await planned([nil, [ioana, mihai]])
        XCTAssertEqual(plan.slot(replacing: plan.meals[0]).own, [OwnWish(people: [ioana, mihai], wish: "no meat")], "Dan has the shared dish there")
        // Others together: the wish isn't theirs.
        await planned([nil, [ioana]])
        XCTAssertEqual(plan.slot(replacing: plan.meals[0]).own, [OwnWish(people: [ioana])])
        // Everyone was put on the shared dish by hand.
        await planned([nil])
        XCTAssertEqual(plan.slot(replacing: plan.meals[0]).own, [])
        // Mihai isn't eating there.
        await planned([nil, [ioana]], leftOut: [mihai])
        XCTAssertEqual(plan.slot(replacing: plan.meals[0]).own, [OwnWish(people: [ioana], wish: "no meat")])
    }

    func testPlanningAgainWhenEveryoneEatsSeparately() async {
        home = [ioana, mihai]
        fake.sample.members = home
        plan.separate.add(ioana)
        plan.separate.setWish("no meat", for: ioana)
        plan.separate.add(mihai)
        // The server gave Ioana the shared one.
        await planned([nil, [mihai]])
        let slot = plan.slot(replacing: plan.meals[0])
        XCTAssertEqual(slot.own, [OwnWish(people: [ioana], wish: "no meat"), OwnWish(people: [mihai])])
        XCTAssertEqual(slot.dishes(for: home), 2)
        // The same for the whole household.
        plan.separate.join(mihai, ioana)
        await planned([nil])
        XCTAssertEqual(plan.slot(replacing: plan.meals[0]).own, [OwnWish(people: [ioana, mihai], wish: "no meat")])
        // With two own ones there is no room for a third.
        home = [ana, mihai, ioana]
        plan.separate = EatsSeparately()
        plan.separate.add(ana)
        await planned([nil, [mihai], [ioana]])
        XCTAssertEqual(plan.slot(replacing: plan.meals[0]).own, [OwnWish(people: [mihai]), OwnWish(people: [ioana])])
    }

    func testTryAgainKeepsWhoEatsSeparately() async {
        remember()
        let slot = plan.slot(dinner, leavingOut: [])
        for answer in [PlanResult(failed: [dinner]), PlanResult(tooMany: [dinner])] {
            fake.saved = []
            await plan.load()
            fake.answers = [.success(answer)]
            plan.plan([slot])
            await plan.wait()
            let left = plan.unplanned[0]
            XCTAssertEqual(left.slots, [slot])
            // The same people, also when the setup says something else by then, but only what they would like now.
            let before = plan.separate
            for wish in ["soup", ""] {
                plan.separate.setWish(wish, for: ioana)
                fake.answers = [.success(answer)]
                plan.planAgain(plan.unplanned[0], PlanStock([], recipes: [], pantry: nil))
                await plan.wait()
                XCTAssertEqual(fake.requests.last?.slots[0].own, [OwnWish(people: [ioana, mihai], wish: wish.isEmpty ? nil : wish), OwnWish(people: [dan])])
            }
            plan.separate = EatsSeparately()
            plan.planAgain(plan.unplanned[0], PlanStock([], recipes: [], pantry: nil))
            await plan.wait()
            XCTAssertEqual(fake.requests.last?.slots[0].own, [OwnWish(people: [ioana, mihai]), OwnWish(people: [dan])])
            plan.separate = before
        }
    }

    func testAfterALostAnswerItIsTheSameRequestWhateverTheSetupSaysNow() async {
        remember()
        let slot = plan.slot(dinner, leavingOut: [])
        fake.answers = [.failure(URLError(.timedOut))]
        plan.plan([slot])
        await plan.wait()
        plan.separate.setWish("soup", for: ioana)
        plan.retry()
        await plan.wait()
        XCTAssertEqual(slot.own[0].wish, "no meat")
        XCTAssertEqual(fake.requests.map(\.slots), [[slot], [slot]])
        XCTAssertEqual(fake.calls.count, 2)
        XCTAssertEqual(fake.calls[0], fake.calls[1])
    }

    // MARK: A wish against an allergy

    /// Ioana and Mihai's dish breaks an allergy.
    private func block(_ wish: String = "with nuts") async {
        remember()
        plan.separate.setWish(wish, for: ioana)
        fake.answers = Array(repeating: .success(PlanResult(blocked: [BlockedMeal(place: dinner, dishes: [
            BlockedMeal.Dish(title: "Walnut cake", checks: [FakeRecipeService.nuts(mihai)], eaters: [ioana, mihai]),
        ])])), count: 4)
        plan.plan([plan.slot(dinner, leavingOut: [])])
        await plan.wait()
    }

    private func another(leavingOut person: UUID? = nil) async -> [OwnWish]? {
        plan.planAgain(plan.blocked[0], leavingOut: person)
        await plan.wait()
        return fake.requests.last?.slots[0].own
    }

    func testPlanAnotherSendsTheWishOfNow() async {
        await block()
        var own = await another()
        XCTAssertEqual(own, [OwnWish(people: [ioana, mihai], wish: "with nuts"), OwnWish(people: [dan])], "Nothing was changed")
        plan.separate.setWish("with seeds", for: ioana)
        own = await another()
        XCTAssertEqual(own, [OwnWish(people: [ioana, mihai], wish: "with seeds"), OwnWish(people: [dan])])
        plan.separate.setWish("", for: ioana)
        own = await another()
        XCTAssertEqual(own, [OwnWish(people: [ioana, mihai]), OwnWish(people: [dan])], "It doesn't come back")
    }

    func testPlanAnotherWithoutSomeoneKeepsTheWishOfTheOthers() async {
        await block()
        plan.separate.setWish("with seeds", for: ioana)
        let own = await another(leavingOut: mihai)
        XCTAssertEqual(own, [OwnWish(people: [ioana], wish: "with seeds"), OwnWish(people: [dan])])
        XCTAssertEqual(fake.requests.last?.leftOut, [mihai])
    }

    func testAWishOnlyReachesThePeopleItWasWrittenFor() async {
        await block()
        // They don't have the same any more.
        plan.separate.giveOwn(mihai)
        let own = await another()
        XCTAssertEqual(own, [OwnWish(people: [ioana, mihai]), OwnWish(people: [dan])])
    }

    func testPlanAnotherAfterSomeoneLeft() async {
        await block()
        home.remove(mihai)
        plan.membersLeft()
        let own = await another()
        XCTAssertEqual(own?.first?.wish, "with nuts", "It is Ioana's")
    }

    func testTheCardSaysTheWishThatWasSent() async {
        await block()
        plan.separate.setWish("with seeds", for: ioana)
        XCTAssertEqual(plan.blocked[0].wishes, [OwnWish(people: [ioana, mihai], wish: "with nuts")])
        // The shared dish is in the way: that had no wish.
        let shared = BlockedMeal(place: dinner, dishes: [
            BlockedMeal.Dish(title: "Walnut cake", checks: [FakeRecipeService.nuts(ana)], eaters: [ana]),
        ], own: plan.blocked[0].own)
        XCTAssertEqual(shared.wishes, [])
        // Dan had none.
        let dans = BlockedMeal(place: dinner, dishes: [
            BlockedMeal.Dish(title: "Walnut cake", checks: [FakeRecipeService.nuts(dan)], eaters: [dan]),
        ], own: plan.blocked[0].own)
        XCTAssertEqual(dans.wishes, [])
        let long = PlanText.wish(OwnWish(people: [ioana], wish: String(repeating: "a", count: 500)), in: nil)
        XCTAssertTrue(long.contains(String(repeating: "a", count: 80) + "…"))
        XCTAssertFalse(long.contains(String(repeating: "a", count: 81)))
    }

    func testWhoeverIsAloneEatsWithNobody() async {
        remember()
        plan.separate.add(ana)
        plan.separate.setWish("soup", for: dan)
        await planned([nil])
        home = [dan]
        XCTAssertEqual(plan.separate, EatsSeparately())
        XCTAssertEqual(plan.slot(dinner, leavingOut: []).own, [])
        XCTAssertEqual(plan.slot(replacing: plan.meals[0]).own, [])
        // And it stays that way when others join.
        plan.membersLeft()
        home = [dan, mihai]
        XCTAssertEqual(plan.separate, EatsSeparately())
    }

    // MARK: Many dishes

    private func week(_ meals: [Meal] = Meal.planned, leavingOut away: Set<UUID> = []) -> [MealSlot] {
        (1...7).flatMap { day in meals.map { plan.slot(MealPlace(day: Day().adding(days: day), meal: $0), leavingOut: away) } }
    }

    /// How many dishes each request has, and on how many days.
    private func parts(_ slots: [MealSlot]) -> [[Int]] {
        PlanJob.parts(slots, for: home).map { part in [part.reduce(0) { $0 + $1.dishes(for: home) }, Set(part.map(\.place.day)).count] }
    }

    func testAPartIsWholeDaysWithAtMostEightDishes() {
        XCTAssertEqual(parts([]), [])
        XCTAssertEqual(parts(week([.dinner])), [[7, 7]])
        XCTAssertEqual(parts(week([.lunch, .dinner])), [[8, 4], [6, 3]])
        XCTAssertEqual(parts(week()), [[6, 2], [6, 2], [6, 2], [3, 1]], "Never a part of a day")
        plan.separate.add(ioana)
        XCTAssertEqual(parts(week([.dinner])), [[8, 4], [6, 3]], "Own dishes count")
        // Someone who isn't eating needs no dish.
        XCTAssertEqual(parts(week([.dinner], leavingOut: [ioana])), [[7, 7]])
        plan.separate.toggle(.lunch, for: ioana)
        plan.separate.add(dan)
        plan.separate.toggle(.lunch, for: dan)
        plan.separate.toggle(.breakfast, for: dan)
        let all = week(Meal.allCases)
        XCTAssertEqual(parts(all), Array(repeating: [9, 1], count: 7), "A day with more goes alone")
        XCTAssertEqual(PlanJob.parts(all.reversed(), for: home).map { $0[0].place.day }, (1...7).map { Day().adding(days: $0) }, "In order")
        XCTAssertEqual(Set(PlanJob.parts(all, for: home).flatMap { $0 }.map(\.place)), Set(all.map(\.place)), "None is lost")
    }

    func testAPartHasNoMoreDaysThanTheServerTakes() {
        let slots = (1...8).map { MealSlot(MealPlace(day: Day().adding(days: $0), meal: .dinner)) }
        XCTAssertEqual(parts(slots), [[7, 7], [1, 1]])
    }

    func testADishForNobodyIsntCounted() {
        for person in [ioana, mihai] { plan.separate.add(person) }
        let slot = plan.slot(dinner, leavingOut: [ana, dan])
        XCTAssertEqual(slot.dishes(for: home), 2, "The first of them is the shared one")
        XCTAssertEqual(slot.dishes(for: home.union([UUID()])), 2 + 1, "Someone else is home")
        XCTAssertEqual(plan.slot(dinner, leavingOut: [ana, dan, mihai]).dishes(for: home), 1)
        XCTAssertEqual(slot.dishes(for: [ana, mihai]), 1, "Whoever left has none")
        XCTAssertEqual(MealSlot(dinner).dishes(for: []), 1)
    }
}
