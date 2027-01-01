import XCTest
@testable import Merinde

/// The recipes and the plan ask for the people the household has.
@MainActor
final class HouseholdLinksTests: XCTestCase {
    private let ana = UUID(), mihai = UUID(), ioana = UUID(), home = UUID()
    private let fake = FakeHouseholdService(), fakeRecipes = FakeRecipeService(), fakePlan = FakePlanService()
    private lazy var household = HouseholdModel(service: fake)
    private lazy var recipes = RecipesModel(service: fakeRecipes)
    private lazy var plan = PlanModel(service: fakePlan, store: UserDefaults(suiteName: UUID().uuidString)!)

    private func live(_ people: UUID...) {
        fake.household = HouseholdInfo(
            id: home, name: "P", members: people.map { HouseholdMember(userID: $0, displayName: nil, role: .member, needs: MemberNeeds(allergies: ["nuts"])) },
            currentUserID: ana)
    }

    override func setUp() async throws {
        household.connect(recipes, plan)
        live(ana, mihai)
        await household.load()
    }

    func testBothKnowWhoIsInTheHousehold() {
        XCTAssertEqual(recipes.members(), [ana, mihai])
        XCTAssertEqual(plan.members(), [ana, mihai])
        XCTAssertEqual(recipes.allergies(), [ana: ["nuts"], mihai: ["nuts"]])
        household.reset()
        XCTAssertEqual(recipes.members(), [])
        XCTAssertNil(recipes.allergies())
    }

    func testThePlanKnowsTheUsualTimes() async {
        XCTAssertEqual(plan.usualTimes(), [:])
        fake.household?.mealTimes = [.dinner: TimeOfDay(minutes: 17 * 60)]
        await household.load()
        XCTAssertEqual(plan.usualTimes(), [.dinner: TimeOfDay(minutes: 17 * 60)])
    }

    func testWhoLeftIsntCountedAnyMoreThoughARecipeStillNamesThem() async {
        var pie = FakeRecipeService.recipe("Pie")
        pie.variants[0].current.checks = [FakeRecipeService.nuts(mihai)]
        fakeRecipes.saved = [pie]
        await recipes.load()
        live(ana)
        await household.load()
        XCTAssertEqual(recipes.knownPeople, [ana])
        XCTAssertEqual(plan.members(), [ana])
        XCTAssertEqual(plan.gone(), [mihai])
    }

    private func planByHand(_ pie: Recipe, seen: String?, timing: MealTiming? = nil) async -> PlanModel.Saved {
        await plan.add(
            pie.id, pie.variants[0], servings: 1, at: MealPlace(day: Day(), meal: .dinner), replacing: [], timing: timing, seen: seen, recipes, household)
    }

    private func question(_ pie: Recipe) -> String? {
        recipes.check(recipes.recipe(pie.id)?.original, of: pie.id, in: household.household).planQuestion
    }

    private func savedPie(_ checks: [MemberCheck]) async -> Recipe {
        var pie = FakeRecipeService.recipe("Pie")
        pie.variants[0].current.checks = checks
        fakeRecipes.saved = [pie]
        await recipes.load()
        return pie
    }

    /// Ioana joined, and this phone doesn't know yet.
    func testAddingARecipeByHandAsksWhenWhoJoinedCantHaveIt() async {
        var pie = await savedPie([MemberCheck(userID: ana), FakeRecipeService.nuts(mihai)])
        recipes.leaveOut(mihai, of: pie.id)
        live(ana, mihai, ioana)
        pie.variants[0].current.checks.append(FakeRecipeService.nuts(ioana))
        fakeRecipes.saved = [pie]
        XCTAssertNil(question(pie))
        let saved = await planByHand(pie, seen: nil)
        XCTAssertEqual(saved, .asks)
        XCTAssertTrue(fakePlan.choices.isEmpty)
        XCTAssertEqual(recipes.check(recipes.recipe(pie.id)?.original, of: pie.id, in: household.household).warnings.map(\.id), [ioana])
        let anyway = await planByHand(pie, seen: question(pie))
        XCTAssertEqual(anyway, .all)
        XCTAssertEqual(fakePlan.choices.first?.map(\.slot.leftOut), [[mihai]])
        fake.currentError = URLError(.notConnectedToInternet)
        let offline = await planByHand(pie, seen: question(pie))
        XCTAssertEqual(offline, .failed)
    }

    /// From the Ready by sheet it asks as from Add to plan.
    func testATimeDoesntGetPastAnAllergy() async {
        let timing = MealTiming(ready: .at(TimeOfDay(minutes: 1140)), cook: mihai)
        var pie = await savedPie([MemberCheck(userID: ana), MemberCheck(userID: mihai)])
        pie.variants[0].current.checks = [MemberCheck(userID: ana), FakeRecipeService.nuts(mihai)]
        fakeRecipes.saved = [pie]
        await recipes.load()
        let saved = await planByHand(pie, seen: nil, timing: timing)
        XCTAssertEqual(saved, .asks)
        XCTAssertTrue(fakePlan.choices.isEmpty)
        let anyway = await planByHand(pie, seen: question(pie), timing: timing)
        XCTAssertEqual(anyway, .all)
        XCTAssertEqual(fakePlan.choices.last?.map(\.ready), [timing.ready])
        XCTAssertEqual(fakePlan.choices.last?.map(\.shared.cook), [timing.cook])
    }

    /// Mihai was left out by hand. Then Ioana left, and this phone doesn't know yet.
    func testAddingARecipeByHandCountsEveryoneWhenSomeoneHasLeft() async {
        live(ana, mihai, ioana)
        await household.load()
        let pie = await savedPie([MemberCheck(userID: ana), MemberCheck(userID: mihai), MemberCheck(userID: ioana)])
        recipes.leaveOut(mihai, of: pie.id)
        live(ana, mihai)
        let saved = await planByHand(pie, seen: nil)
        XCTAssertEqual(saved, .all)
        XCTAssertEqual(fakePlan.choices.last?.map(\.slot.leftOut), [[]])
    }

    /// Mihai had an allergy already, so the old check says nothing about the new one.
    func testAddingARecipeByHandAsksWhenAMemberAddedAnAllergy() async {
        var pie = await savedPie([MemberCheck(userID: ana), MemberCheck(userID: mihai)])
        XCTAssertNil(question(pie))
        fake.household = HouseholdInfo(
            id: home, name: "P", members: [ana, mihai].map {
                HouseholdMember(userID: $0, displayName: nil, role: .member, needs: MemberNeeds(allergies: $0 == mihai ? ["nuts", "milk"] : ["nuts"]))
            }, currentUserID: ana)
        pie.variants[0].current.checks[1] = FakeRecipeService.nuts(mihai)
        fakeRecipes.saved = [pie]
        // Without the new checks nobody knows, also when it is tried again.
        fakeRecipes.loadError = URLError(.timedOut)
        for _ in 1...2 {
            let blind = await planByHand(pie, seen: nil)
            XCTAssertEqual(blind, .failed)
        }
        fakeRecipes.loadError = nil
        let saved = await planByHand(pie, seen: nil)
        XCTAssertEqual(saved, .asks)
        XCTAssertTrue(fakePlan.choices.isEmpty)
    }

    /// Who eats a meal hangs on who is there, and the server knows best.
    func testThePlanIsReadAgainWhenSomeoneLeavesOrJoins() async {
        let meal = { [mihai] (leftOut: Set<UUID>) in
            PlannedMeal(id: mihai, place: MealPlace(day: Day(), meal: .dinner), variantID: nil, servings: 1, leftOut: leftOut)
        }
        fakePlan.saved = [meal([mihai])]
        await plan.load()
        fakePlan.loadError = URLError(.timedOut)
        live(ana)
        await household.load()
        XCTAssertEqual(plan.meals.map(\.leftOut), [[]], "Also when the plan can't be read")
        fakePlan.loadError = nil
        fakePlan.saved = [meal([ana])]
        live(ana, mihai)
        await household.load()
        await until { self.plan.meals.map(\.leftOut) == [[self.ana]] }
        XCTAssertTrue(plan.gone().isEmpty, "Mihai is back")
    }
}
