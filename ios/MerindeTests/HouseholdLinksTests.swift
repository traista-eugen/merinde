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

    /// Ioana joined, and this phone doesn't know yet.
    func testAddingARecipeByHandAsksWhenWhoJoinedCantHaveIt() async {
        var pie = FakeRecipeService.recipe("Pie")
        pie.variants[0].current.checks = [FakeRecipeService.nuts(mihai)]
        fakeRecipes.saved = [pie]
        await recipes.load()
        recipes.leaveOut(mihai, of: pie.id)
        live(ana, mihai, ioana)
        let question = { [recipes, household] in recipes.check(pie.original, of: pie.id, in: household.household).planQuestion }
        let choice = MealChoice(slot: MealSlot(MealPlace(day: Day(), meal: .dinner), leftOut: recipes.leftOut(of: pie.id)), variantID: pie.variants[0].id, servings: 1)
        let seen = question()
        let saved = await plan.set(choice, seen: seen, question: question)
        XCTAssertEqual(saved, .asks)
        XCTAssertTrue(question()?.contains("nuts") == true)
        XCTAssertTrue(fakePlan.choices.isEmpty)
        let anyway = await plan.set(choice, seen: question(), question: question)
        XCTAssertEqual(anyway, .all)
        XCTAssertEqual(fakePlan.choices.first?.map(\.slot.leftOut), [[mihai]])
        fake.currentError = URLError(.notConnectedToInternet)
        let offline = await plan.set(choice, seen: question(), question: question)
        XCTAssertEqual(offline, .failed)
    }
}
