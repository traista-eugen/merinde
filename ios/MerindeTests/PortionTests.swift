import XCTest
@testable import Merinde

/// Who takes how much, and what that says about what to cook ([rules](../../docs/portions.md#3-portion-size-per-person)).
@MainActor
final class PortionTests: XCTestCase {
    private let ana = UUID(), mihai = UUID(), ioana = UUID()
    private let fake = FakePlanService(), fakeRecipes = FakeRecipeService(), fakeHome = FakeHouseholdService()
    private lazy var plan = PlanModel(service: fake, store: UserDefaults(suiteName: "portion-tests")!)
    private lazy var recipes = RecipesModel(service: fakeRecipes)
    private lazy var household = HouseholdModel(service: fakeHome)
    private let dinner = MealPlace(day: Day(), meal: .dinner), soup = FakeRecipeService.recipe("Soup")

    override func setUp() async throws {
        plan.members = { [ana, mihai] in [ana, mihai] }
        fake.me = ana
        fake.sample.portions = [(ana, nil), (mihai, 1.5)]
        fakeRecipes.saved = [soup]
    }

    override func tearDown() { UserDefaults().removePersistentDomain(forName: "portion-tests") }

    private func dish(
        _ parts: [Double] = [], servings: Int? = nil, toCook: Int? = nil, cooked: CookedDish = CookedDish(), isCooked: Bool = false
    ) -> PlannedMeal {
        PlannedMeal(
            id: UUID(), place: dinner, variantID: soup.variants[0].id, servings: servings, toCook: toCook,
            parts: zip([ana, mihai, ioana], parts).map { EaterPart(person: $0, size: $1) }, cooked: cooked, isCooked: isCooked)
    }

    private func planDinner(_ meal: PlannedMeal? = nil) async {
        fake.sample.members = [ana, mihai]
        fake.saved = [meal ?? dish()]
        fake.sample.workOut()
        await plan.load()
    }

    /// Never fails to be there, so that a test that breaks doesn't take the others with it.
    private var now: PlannedMeal { plan.meals.first ?? dish() }
    private var sizes: [Double] { now.parts.map(\.size) }

    // MARK: Sharing out

    func testTheRestIsLeft() {
        let shares = DishShares(dish([1.5, 1, 0.75], toCook: 4, cooked: CookedDish(amount: .init(value: 1_600, unit: .g))))
        XCTAssertEqual(shares.left, 0.75)
        XCTAssertFalse(shares.isTooLittle)
        XCTAssertEqual(shares.weight(1.5), 600)
        XCTAssertEqual(shares.leftWeight, 300)
        XCTAssertEqual(PortionText.rest(shares), "¾ serving left")
    }

    func testTooLittleIsSharedInTheSameProportion() {
        let shares = DishShares(dish([1.5, 1, 1], servings: 3, toCook: 3, cooked: CookedDish(amount: .init(value: 1_400, unit: .ml))))
        XCTAssertTrue(shares.isTooLittle)
        XCTAssertEqual(shares.left, 0)
        XCTAssertNil(shares.leftWeight)
        XCTAssertEqual(shares.weight(1.5) ?? 0, 600, accuracy: 0.001)
        XCTAssertEqual([1.5, 1, 1].compactMap(shares.weight).reduce(0, +), 1_400, accuracy: 0.001, "All of it, and no more")
        XCTAssertEqual(PortionText.rest(shares), "4 servings would be enough for everyone. With 3, each gets a bit less.")
    }

    func testTheNumberOnThePageCountsUntilItIsCooked() {
        XCTAssertEqual(DishShares(dish([1, 1], toCook: 2), cooking: 6).servings, 6)
        XCTAssertEqual(DishShares(dish([1, 1], toCook: 2, cooked: CookedDish(servings: 4)), cooking: nil).servings, 4)
        XCTAssertEqual(DishShares(dish([1, 1], toCook: 2, cooked: CookedDish(servings: 4), isCooked: true), cooking: 6).servings, 4)
        XCTAssertNil(DishShares(dish([1, 1], toCook: 2)).weight(1), "Not from the raw ingredients")
    }

    func testTheWords() {
        XCTAssertEqual([0.5, 0.75, 1, 1.25, 2].map(PortionText.servings), ["½ serving", "¾ serving", "1 serving", "1¼ servings", "2 servings"])
        XCTAssertEqual([nil, 1, 0.75, 1.5].map(PortionText.named), [nil, nil, "Small portion, ¾", "Large portion, 1½"])
        XCTAssertEqual(PortionText.weight(604, .g), "about 600\u{a0}g")
        let home = HouseholdInfo(
            id: UUID(), name: "", members: [
                HouseholdMember(userID: ana, displayName: "Ana", role: .owner), HouseholdMember(userID: mihai, displayName: "Mihai", role: .member),
            ], currentUserID: ioana)
        XCTAssertEqual(PortionText.parts(DishShares(dish([1.5, 1], toCook: 3)), in: home), "Ana\u{a0}1½ · Mihai\u{a0}1")
    }

    // MARK: How many to cook

    private func home(_ portions: Double?...) -> HouseholdInfo {
        HouseholdInfo(
            id: UUID(), name: "", members: zip([ana, mihai, ioana], portions).map {
                HouseholdMember(userID: $0, displayName: nil, role: .member, portion: $1)
            }, currentUserID: ana)
    }

    func testPortionsAddUpToWholeServings() {
        let home = home(nil, 1.5, 0.75)
        XCTAssertEqual(home.servings(for: nil), 4)
        XCTAssertEqual(home.servings(for: [mihai]), 2)
        XCTAssertEqual(home.servings(for: [ana, ioana]), 2)
        XCTAssertEqual(home.servings(for: [ana, UUID()]), 2, "Whom this phone doesn't know yet counts as one")
        XCTAssertEqual(home.servings(for: []), 1)
    }

    func testTheRecipeAndWhatIsMissingAreForWhatIsCooked() {
        let written = soup.variants[0].current.content.servings
        func content(_ meal: PlannedMeal) -> Int? { PlanStock([meal], recipes: [soup], pantry: []).dishes.first?.content?.servings }
        XCTAssertEqual(content(dish([1, 1.5], toCook: 3)), 3)
        XCTAssertEqual(content(dish(servings: 6, toCook: 6)), 6)
        XCTAssertEqual(content(dish()), written)
    }

    func testOnlyANumberThatSomeoneChoseIsSent() {
        var servings = PlanServings()
        XCTAssertNil(servings.chosen(picked: nil, portions: 3))
        XCTAssertEqual(servings.shown(picked: nil, portions: 3), 3)
        XCTAssertEqual(servings.chosen(picked: 6, portions: 3), 6, "Picked on the recipe's page")
        servings.choose(5)
        XCTAssertEqual(servings.chosen(picked: 6, portions: 3), 5)
        servings.choose(3)
        XCTAssertNil(servings.chosen(picked: 6, portions: 3), "Back to everyone's portions")
    }

    func testANewRecipeForSomeoneIsForTheirPortion() async throws {
        fakeHome.household = home(nil, 1.5)
        household.connect(recipes, plan)
        await household.load()
        await recipes.load()
        fakeRecipes.answers = [.success(FakeRecipeService.generated(soup))]
        _ = try await recipes.writeRecipe("Soup", for: [mihai], AICall())
        XCTAssertEqual(fakeRecipes.requests.map(\.servings), [2])
    }

    // MARK: Undo

    func testUndoSendsNoServingsThatNobodyChose() async {
        await planDinner()
        XCTAssertEqual(now.toCook, 3)
        for chosen in [nil, 6] {
            await planDinner(dish(servings: chosen))
            let gone = plan.meals
            _ = await plan.remove(gone)
            let isBack = await plan.putBack(gone)
            XCTAssertTrue(isBack)
            XCTAssertEqual(fake.choices.last?.map(\.shared.servings), [chosen])
            XCTAssertEqual(now.toCook, chosen ?? 3)
        }
    }

    func testUndoOfARemovalSaysAgainWhatCameOutOfThePot() async {
        let pot = CookedDish(amount: .init(value: 1_600, unit: .g), servings: 5)
        for isCooked in [true, false] {
            await planDinner(dish(cooked: pot, isCooked: isCooked))
            let gone = plan.meals
            _ = await plan.remove(gone)
            let isBack = await plan.putBack(gone)
            XCTAssertTrue(isBack)
            XCTAssertNotEqual(now.id, gone.first?.id)
            XCTAssertEqual(now.cooked, pot)
            XCTAssertEqual(now.isCooked, isCooked)
        }
        XCTAssertEqual(fake.pots.map(\.isCooked), [true, nil])
    }

    func testCookedItSendsHowManyAndUndoBringsBackWhatWasThere() async throws {
        let before = CookedDish(amount: .init(value: 900, unit: .g))
        await planDinner(dish(cooked: before))
        try await plan.setCooked(true, servings: 6, now.id)
        XCTAssertEqual(fake.pots.last?.cooked, CookedDish(servings: 6))
        XCTAssertEqual(now.cooked, CookedDish(amount: before.amount, servings: 6))
        try await plan.setCooked(false, now.id)
        XCTAssertFalse(now.isCooked)
        XCTAssertEqual(now.cooked, before)
    }

    func testTheCookedSheetSendsItsOwnNumber() async {
        await planDinner()
        let pantry = PantryModel(service: FakePantryService()), model = CookedModel(soup.variants[0].current.content, servings: 3, opened: now.id)
        await pantry.load()
        model.servings = 7
        let saved = await model.save(soup.variants[0].id, in: pantry, plan: plan)
        XCTAssertEqual(saved?.planned, now.id)
        XCTAssertEqual(now.cooked.servings, 7)
    }

    // MARK: Taking more or less

    func testMoreShowsAtOnceWithWhatToCook() async {
        await planDinner()
        let seen = Counter()
        fake.whileWaiting = { @MainActor [plan] in
            if plan.meals.first?.parts.map(\.size) == [2, 1.5], plan.meals.first?.toCook == 4 { _ = seen.next() }
        }
        let isSaved = await plan.setPart(2, shown: 2, now.id, of: ana)
        XCTAssertTrue(isSaved)
        XCTAssertEqual(seen.count, 1)
        XCTAssertEqual(sizes, [2, 1.5])
        XCTAssertEqual(now.toCook, 4)
        _ = await plan.setPart(nil, shown: 1, now.id, of: ana)
        XCTAssertEqual(fake.parts, [2, nil])
        XCTAssertEqual(sizes, [1, 1.5])
    }

    func testAChosenNumberDoesntFollowTheParts() async {
        await planDinner(dish(servings: 6))
        fake.whileWaiting = { @MainActor [plan] in XCTAssertEqual(plan.meals.first?.toCook, 6) }
        _ = await plan.setPart(2, shown: 2, now.id, of: ana)
        XCTAssertEqual(now.toCook, 6)
        XCTAssertEqual(now.servings, 6)
    }

    func testQuickTapsAreSavedInOrder() async {
        await planDinner()
        let gate = Gate(), id = now.id
        fake.whileWaiting = { await gate.wait() }
        let first = Task { await plan.setPart(1.25, shown: 1.25, id, of: ana) }
        await until { self.fake.parts.count == 1 }
        // Tasks, so that one which waits too makes the test fail and not hang.
        let more = [1.5, 1.75].map { size in Task { await plan.setPart(size, shown: size, id, of: ana) } }
        await until { self.sizes == [1.75, 1.5] }
        // Someone's change arrives meanwhile, with the old part.
        await plan.load()
        XCTAssertEqual(sizes, [1.75, 1.5])
        gate.open()
        _ = await first.value
        for task in more { _ = await task.value }
        XCTAssertEqual(fake.parts, [1.25, 1.75])
        XCTAssertEqual(sizes, [1.75, 1.5])
    }

    func testAPartThatCouldntBeSavedIsAsBefore() async {
        await planDinner()
        fake.saveError = APIError.later(nil)
        let isSaved = await plan.setPart(2, shown: 2, now.id, of: ana)
        XCTAssertFalse(isSaved)
        XCTAssertEqual(sizes, [1, 1.5])
        XCTAssertEqual(now.toCook, 3)
    }

    func testAPartOfADishThatIsGoneReadsThePlanAgain() async {
        await planDinner()
        let id = now.id
        fake.saved = []
        let isSaved = await plan.setPart(2, shown: 2, id, of: ana)
        XCTAssertFalse(isSaved)
        XCTAssertTrue(plan.meals.isEmpty)
    }

    func testAnOpenRecipeFollowsThePlanUntilSomeonePicksANumber() async {
        await planDinner()
        let variant = soup.variants[0]
        guard case .planned(_, var page) = plan.route(to: soup.id, variant, for: now) else { return XCTFail() }
        XCTAssertEqual(page.servings(of: variant), 3)
        page.show(variant, planned: 4)
        XCTAssertEqual(page.servings(of: variant), 4)
        page.setServings(8, of: variant)
        page.show(variant, planned: 5)
        XCTAssertEqual(page.servings(of: variant), 8)
    }

    // MARK: Someone's portion

    func testAPortionShowsAtOnceAndThePlanIsReadAgain() async {
        fakeHome.household = home(nil, nil)
        household.connect(recipes, plan)
        await household.load()
        let reads = fake.reads
        fakeHome.whileWaiting = { @MainActor [household, mihai] in
            XCTAssertEqual(household.household?.members.first { $0.userID == mihai }?.portion, 1.5)
        }
        await household.setPortion(1.5, of: mihai)
        XCTAssertEqual(fakeHome.savedPortions.map(\.member), [mihai], "Anyone sets anyone's")
        XCTAssertEqual(household.household?.members.map(\.portion), [nil, 1.5])
        XCTAssertGreaterThan(fake.reads, reads)
    }

    func testPortionsAreSavedOneAfterTheOtherAndTheLatestLast() async {
        fakeHome.household = home(nil, nil)
        await household.load()
        let gate = Gate()
        fakeHome.whileWaiting = { await gate.wait() }
        let first = Task { await household.setPortion(1.25, of: mihai) }
        await until { self.fakeHome.savedPortions.count == 1 }
        let more = [(1.5, mihai), (0.75, ana)].map { size, person in Task { await household.setPortion(size, of: person) } }
        await until { self.household.household?.members.map(\.portion) == [0.75, 1.5] }
        XCTAssertEqual(fakeHome.savedPortions.count, 1)
        gate.open()
        await first.value
        for task in more { await task.value }
        XCTAssertEqual(fakeHome.savedPortions.count, 3)
        XCTAssertEqual(fakeHome.household?.members.map(\.portion), [0.75, 1.5])
        XCTAssertEqual(household.household?.members.map(\.portion), [0.75, 1.5])
    }

    func testAPortionThatCouldntBeSavedIsAsBefore() async {
        fakeHome.household = home(nil, 1.5)
        await household.load()
        fakeHome.portionError = URLError(.notConnectedToInternet)
        await household.setPortion(2, of: mihai)
        XCTAssertEqual(household.household?.members.map(\.portion), [nil, 1.5])
        XCTAssertEqual(household.failure?.action, .portion)
    }

    func testAPortionOfSomeoneWhoLeftReadsTheHouseholdAgain() async {
        fakeHome.household = home(nil, 1.5)
        await household.load()
        fakeHome.household = home(nil)
        fakeHome.portionError = APIError.refused(.gone)
        await household.setPortion(2, of: mihai)
        XCTAssertEqual(household.household?.members.count, 1)
    }

    func testThePlanIsReadWhenPeopleOrRecipesChange() {
        XCTAssertEqual(LiveTable.ofPlan, [.plan, .household, .recipes])
        XCTAssertEqual(Set(["meal_plan_entry", "member", "recipe"].compactMap(LiveTable.init)), LiveTable.ofPlan)
    }
}
