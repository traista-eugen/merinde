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

    func testAPlanForChosenPeopleReadsTheHousehold() async {
        live(ana, mihai, ioana)
        plan.plan([MealSlot(MealPlace(day: Day(), meal: .dinner), eaters: [ana])])
        await until { !plan.isPlanning }
        XCTAssertEqual(fakePlan.requests.map(\.eaters), [[ana, ioana]])
        fake.currentError = URLError(.notConnectedToInternet)
        plan.plan([MealSlot(MealPlace(day: Day(), meal: .lunch), eaters: [ana])])
        await until { !plan.isPlanning }
        XCTAssertEqual(plan.job?.status, .failed(.offline))
        XCTAssertEqual(fakePlan.requests.count, 1)
    }
}
