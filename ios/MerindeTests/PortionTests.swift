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
        _ parts: [Double] = [], servings: Int? = nil, toCook: Int? = nil, cookedServings: Int? = nil, isCooked: Bool = false
    ) -> PlannedMeal {
        PlannedMeal(
            id: UUID(), place: dinner, variantID: soup.variants[0].id, servings: servings, toCook: toCook,
            parts: zip([ana, mihai, ioana], parts).map { EaterPart(person: $0, size: $1) }, cookedServings: cookedServings, isCooked: isCooked)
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
        let shares = DishShares(dish([1.5, 1, 0.75], toCook: 4), of: food([(1_600, "g", "lentils")]))
        XCTAssertEqual(shares.left, 0.75)
        XCTAssertFalse(shares.isTooLittle)
        XCTAssertEqual(shares.weight(1.5), 600)
        XCTAssertEqual(shares.leftWeight, 300)
        XCTAssertEqual(PortionText.rest(shares), "¾ serving left")
    }

    func testTooLittleIsSharedInTheSameProportion() {
        let shares = DishShares(dish([1.5, 1, 1], servings: 3, toCook: 3), of: food([(1_600, "g", "lentils")]))
        XCTAssertTrue(shares.isTooLittle)
        XCTAssertEqual(shares.left, 0)
        XCTAssertNil(shares.leftWeight)
        XCTAssertEqual(shares.weight(1.5) ?? 0, 514.3, accuracy: 0.1)
        XCTAssertEqual([1.5, 1, 1].compactMap(shares.weight).reduce(0, +), 1_200, accuracy: 0.001, "All of it, and no more")
        XCTAssertEqual(PortionText.rest(shares), "4 servings would be enough for everyone. With 3, each gets a bit less.")
    }

    func testTheNumberOnThePageCountsUntilItIsCooked() {
        XCTAssertEqual(DishShares(dish([1, 1], toCook: 2), cooking: 6).servings, 6)
        XCTAssertEqual(DishShares(dish([1, 1], toCook: 2, cookedServings: 4), cooking: nil).servings, 4)
        XCTAssertEqual(DishShares(dish([1, 1], toCook: 2, cookedServings: 4, isCooked: true), cooking: 6).servings, 4)
    }

    // MARK: Grams from the ingredients

    private func food(_ ingredients: [(Double?, String?, String)], servings: Int = 4) -> RecipeContent {
        RecipeContent(
            servings: servings, totalMinutes: 30,
            ingredients: ingredients.map { Ingredient(name: $0.2, quantity: $0.0, unit: $0.1, allergens: [], productID: nil) }, steps: [])
    }

    /// Grams of a serving, to the whole gram.
    private func grams(_ ingredients: [(Double?, String?, String)], servings: Int = 4, steps: [String] = [], title: String = "") -> Double? {
        let content = food(ingredients, servings: servings)
        return RecipeContent(servings: servings, totalMinutes: 30, ingredients: content.ingredients, steps: steps).gramsPerServing(title: title)?.rounded()
    }

    func testAServingWeighsWhatIsInIt() {
        // 600 + 2 × 110 + 500 + 2 × 5 g, and what is to taste doesn't count.
        let dinner = food([(0.6, "kg", "chicken"), (2, "pc", "onions"), (500, "ml", "stock"), (2, "clove", "garlic"), (nil, nil, "pepper")])
        XCTAssertEqual(dinner.gramsPerServing(title: "") ?? 0, 332.5, accuracy: 0.001)
        XCTAssertEqual(grams([(300, "g", "orez")], servings: 2), 150)
        XCTAssertEqual(DishShares(dish([2, 1], toCook: 3), of: dinner).weight(2) ?? 0, 665, accuracy: 0.001, "It goes by the serving, not by how many are cooked")
    }

    /// Without the chicken the number would be far too small.
    func testNoGramsWhenSomethingHeavyCantBeWeighed() {
        let dinner = food([(500, "g", "rice"), (1, "pc", "chicken")])
        XCTAssertNil(dinner.gramsPerServing(title: ""))
        XCTAssertNil(DishShares(dish([1, 1], toCook: 2), of: dinner).weight(1))
        XCTAssertNil(grams([]))
        XCTAssertNil(grams([(nil, nil, "salt")]))
        XCTAssertNil(DishShares(dish([1, 1], toCook: 2)).weight(1))
        for heavy in ["file de macrou cu piper", "chicken with basil", "peppers", "stuffed red peppers", "sare de lămâie cu pui"] {
            XCTAssertNil(grams([(400, "g", "rice"), (2, "pc", heavy)]), heavy)
        }
    }

    func testNoGramsWhenSomethingHeavyHasNoAmount() {
        for heavy in ["Chicken thighs", "pulpe de pui", "water", "pui cu cimbru", "peppers", "sweet pepper", "red pepper", "ardei gras", "pepper, chopped"] {
            XCTAssertNil(grams([(nil, nil, heavy), (400, "g", "rice")]), heavy)
        }
        for light in ["salt and pepper", "sare și piper negru proaspăt măcinat", "parsley, finely chopped", "pătrunjel pentru decor", "salt to taste", "ulei", "oil for frying", "freshly ground black pepper", "piper boabe", "ardei iute", "boia de ardei dulce", "red chilli"] {
            XCTAssertEqual(grams([(nil, nil, light), (400, "g", "rice")]), 100, light)
        }
    }

    func testABellPepperWeighsAndAChilliDoesnt() {
        for bell in ["ardei", "ardei gras", "ardei gras roșu", "ardei grași", "ardei capia", "red pepper", "red peppers", "sweet pepper", "bell pepper"] {
            XCTAssertEqual(grams([(300, "g", "rice"), (2, "pc", bell)]), 150, bell)
        }
        for spice in ["ardei iute", "ardei iuți roșii", "red chilli", "chili peppers", "piper", "piper negru"] {
            XCTAssertEqual(grams([(400, "g", "rice"), (2, "pc", spice)]), 100, spice)
        }
        XCTAssertEqual(grams([(400, "g", "rice"), (5, "g", "black pepper"), (nil, nil, "pepper")]), 101)
        XCTAssertNil(grams([(400, "g", "rice"), (2, "pc", "pepper")]), "Counted, it is no spice")
        XCTAssertEqual(grams([(400, "g", "rice"), (2, "pc", "limes")]), 135)
    }

    func testNextToNothingIsNoNumber() {
        let salt = food([(5, "g", "salt"), (nil, nil, "pepper")])
        XCTAssertNil(DishShares(dish([1, 1], toCook: 3), of: salt).weight(1))
        XCTAssertNil(DishShares(dish([1, 1], toCook: 3), of: salt).leftWeight)
        XCTAssertEqual(DishShares(dish([1, 1], toCook: 3), of: food([(40, "g", "nuts")])).weight(1), 10)
    }

    func testAFewLeavesDontTakeTheGramsAway() {
        for light in ["bay leaves", "foi de dafin", "mint leaves", "crenguțe de cimbru"] {
            XCTAssertEqual(grams([(400, "g", "beans"), (2, "pc", light)]), 100, light)
        }
    }

    func testOilForFryingStaysInThePan() {
        for (oil, unit) in [
            ("sunflower oil", "g"), ("ulei de floarea-soarelui", "g"), ("oil for frying", "l"), ("sunflower oil, for frying", "l"), ("lard", "g"),
            ("untură", "g"), ("restul de ulei", "l"), ("Lard for frying", "g"),
        ] {
            XCTAssertEqual(grams([(800, "g", "potatoes"), (unit == "l" ? 1 : 500, unit, oil)]), 227, oil)
        }
        XCTAssertEqual(grams([(800, "g", "potatoes"), (40, "g", "olive oil")]), 210)
        XCTAssertEqual(grams([(800, "g", "potatoes"), (0.5, "cup", "oil")]), 227)
        for food in ["tuna in oil", "oil-packed tuna", "sardines with oil"] { XCTAssertEqual(grams([(800, "g", food)]), 200, food) }
    }

    /// A cup of leaves is no 250 g.
    func testACupCountsOnlyOfAFoodThatIsKnown() {
        for unknown in ["baby spinach", "sugar snap peas", "rice noodles", "powdered sugar", "orez expandat"] {
            XCTAssertNil(grams([(6, "cup", unknown), (100, "g", "feta")], servings: 2), unknown)
        }
        for (known, weight) in [
            ("chicken stock", 250.0), ("supă de pui", 250), ("oat milk", 250), ("basmati rice", 213), ("făină de grâu", 133), ("cocoa powder", 100),
            ("flour, sifted", 133), ("fulgi de ovăz", 100),
        ] {
            XCTAssertEqual(grams([(1, "cup", known)], servings: 1, title: "Soup"), weight, known)
        }
        XCTAssertNil(grams([(0.2, "cup", "baby spinach"), (100, "g", "feta")]), "However little")
        // A spoon each of something unknown is a few grams more or less.
        XCTAssertEqual(grams([(400, "g", "beans"), (4, "tbsp", "pesto")]), 115)
        XCTAssertNil(grams([(400, "g", "beans"), (5, "tbsp", "pesto")]))
    }

    func testABunchCountsOnlyOfHerbs() {
        for heavy in ["asparagus", "ridichi", "spring onions", "spanac"] { XCTAssertNil(grams([(2, "bunch", heavy), (2, "pc", "eggs")], servings: 2), heavy) }
        for herbs in ["parsley", "mărar proaspăt", "fresh basil"] { XCTAssertEqual(grams([(2, "pc", "eggs"), (1, "bunch", herbs)], servings: 1), 160, herbs) }
    }

    func testWaterCountsOnlyWhenItStaysInTheDish() {
        func with(_ water: Double, _ name: String = "water", _ other: String = "spaghetti", steps: [String] = [], title: String = "") -> Double? {
            grams([(400, "g", other), (water, "l", name)], steps: steps, title: title)
        }
        XCTAssertNil(with(4))
        XCTAssertNil(with(4, "apă"))
        XCTAssertNil(with(1.5))
        for name in ["water for boiling", "water, to boil the pasta", "apă pentru fiert pastele"] { XCTAssertNil(with(0.4, name, title: "Soup"), name) }
        XCTAssertEqual(with(0.4), 200, "A glass each stays")
        XCTAssertEqual(with(0.4, "water", "beans", steps: ["Drain the beans."]), 200, "Something else is drained")
        // Soup keeps it, up to a deep plate.
        XCTAssertEqual(with(2, "apă", "linte", title: "Supă cremă de linte"), 600)
        XCTAssertEqual(with(2, "water", "carrots", title: "Carrot soup"), 600)
        XCTAssertNil(with(3.2, "water", "carrots", title: "Carrot soup"))
        XCTAssertNil(with(2, "water", "potatoes", title: "Mashed potatoes"))
        // What takes it up, unless it is poured away.
        XCTAssertEqual(with(0.8, "water", "basmati rice"), 300)
        XCTAssertEqual(with(1.6, "apă", "mălai"), 500)
        XCTAssertEqual(with(0.6, "boiling water", "couscous"), 250)
        XCTAssertNil(with(1.6, "water", "rice noodles"))
        XCTAssertNil(with(1.7, "water", "rice"))
        for step in ["Drain the rice.", "Scurge orezul.", "Strecoară."] { XCTAssertNil(with(0.8, "water", "rice", steps: [step]), step) }
        XCTAssertNil(grams([(400, "g", "beans"), (2, "l", "water"), (2, "l", "water")], title: "Soup"), "All of it together")
        XCTAssertNil(with(2, "water", "beans", steps: ["Drain the beans."], title: "Bean soup"), "Another water may be poured away")
    }

    func testStockCountsLikeWater() {
        func with(_ stock: Double, _ name: String = "chicken stock", _ other: String = "chicken breast", steps: [String] = [], title: String = "") -> Double? {
            grams([(600, "g", other), (stock, "l", name)], steps: steps, title: title)
        }
        XCTAssertNil(with(2))
        XCTAssertNil(with(2, "supă de pui", "piept de pui"))
        for name in ["stock for poaching", "chicken stock, for boiling", "supă pentru fiert"] { XCTAssertNil(with(0.4, name, title: "Soup"), name) }
        XCTAssertEqual(with(0.6), 300, "A sauce keeps it")
        XCTAssertNil(with(0.7))
        XCTAssertNil(with(0.6, "water"))
        XCTAssertNil(with(0.6, steps: ["Drain."]))
        XCTAssertEqual(with(1.4, "vegetable broth", "rice"), 500)
        XCTAssertEqual(with(2, title: "Supă de pui"), 650)
        let ramen = [(200.0, "g", "noodles"), (1.5, "l", "water"), (1, "l", "stock")] as [(Double?, String?, String)]
        XCTAssertNil(grams(ramen, servings: 2, steps: ["Boil the noodles and drain them."], title: "Ramen"))
        XCTAssertNil(grams([(400, "g", "carrots"), (1.8, "l", "water"), (1.8, "l", "stock")], title: "Soup"), "Both together")
    }

    func testTheWords() {
        XCTAssertEqual([0.5, 0.75, 1, 1.25, 2].map(PortionText.servings), ["½ serving", "¾ serving", "1 serving", "1¼ servings", "2 servings"])
        XCTAssertEqual([nil, 1, 0.75, 1.5].map(PortionText.named), [nil, nil, "Small portion, ¾", "Large portion, 1½"])
        XCTAssertEqual([42, 332.5, 604].map(PortionText.weight), ["about 40\u{a0}g", "about 350\u{a0}g", "about 600\u{a0}g"])
        XCTAssertEqual(PortionText.rawWeight(204), "about 200\u{a0}g of raw ingredients")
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

    func testUndoOfARemovalSaysAgainHowManyWereCooked() async {
        for isCooked in [true, false] {
            await planDinner(dish(cookedServings: isCooked ? 5 : nil, isCooked: isCooked))
            let gone = plan.meals
            _ = await plan.remove(gone)
            let isBack = await plan.putBack(gone)
            XCTAssertTrue(isBack)
            XCTAssertNotEqual(now.id, gone.first?.id)
            XCTAssertEqual(now.cookedServings, isCooked ? 5 : nil)
            XCTAssertEqual(now.isCooked, isCooked)
        }
        XCTAssertEqual(fake.cookings.map(\.servings), [5])
    }

    func testCookedItSendsHowManyAndUndoForgetsIt() async throws {
        await planDinner()
        try await plan.setCooked(true, servings: 6, now.id)
        XCTAssertEqual(fake.cookings.last?.servings, 6)
        XCTAssertEqual(now.cookedServings, 6)
        try await plan.setCooked(false, now.id)
        XCTAssertFalse(now.isCooked)
        XCTAssertNil(now.cookedServings)
    }

    func testTheCookedSheetSendsItsOwnNumber() async {
        await planDinner()
        let pantry = PantryModel(service: FakePantryService()), model = CookedModel(soup.variants[0].current.content, servings: 3, for: .dish(Cooking.Meal(now)))
        await pantry.load()
        model.servings = 7
        let saved = await model.save(soup.variants[0].id, in: pantry, plan: plan)
        XCTAssertEqual(saved?.planned, now.id)
        XCTAssertEqual(now.cookedServings, 7)
    }

    // MARK: Taking more or less

    /// What the server kept when it was cooked may be from another goal: null would bring that back, not today's.
    func testNothingIsWorkedOutForACookedDish() {
        let nutrition = RecipeNutrition(perServing: .init(kcal: 400, protein: 10), isEstimated: false, lines: []), goal = CalorieGoal(kcal: 2_000)
        XCTAssertNil(WorkedOutPart(of: dish(isCooked: true), nutrition, portion: 1.5, goal: goal))
        XCTAssertNil(WorkedOutPart(of: dish(isCooked: true), nil, portion: 1.5, goal: nil))
        let planned = WorkedOutPart(of: dish(), nutrition, portion: 2, goal: goal)
        XCTAssertEqual(planned?.size, 1.5)
        XCTAssertEqual(planned?.fits, true)
        XCTAssertEqual(WorkedOutPart(of: dish(), nil, portion: 1.5, goal: goal)?.size, 1.5, "Without calories the portion counts")
        XCTAssertEqual(WorkedOutPart(of: dish(), nutrition, portion: nil, goal: nil)?.size, 1)
    }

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

    /// The plan takes a while to be read, and nobody waits for it with the next tap.
    func testATapWhileThePlanIsReadIsSentToo() async {
        fakeHome.household = home(nil, nil)
        await household.load()
        let gate = Gate(), reads = Counter()
        household.onPortionsSaved = { if reads.next() == 1 { await gate.wait() } }
        let first = Task { await household.setPortion(1.25, of: mihai) }
        await until { reads.count == 1 }
        let second = Task { await household.setPortion(1.5, of: mihai) }
        await until { self.fakeHome.savedPortions.count == 2 }
        XCTAssertEqual(fakeHome.savedPortions.map(\.portion), [1.25, 1.5])
        gate.open()
        _ = await (first.value, second.value)
        XCTAssertEqual(fakeHome.household?.members.map(\.portion), [nil, 1.5])
        XCTAssertEqual(reads.count, 2, "The plan has other parts again")
        // Nothing is kept as unsaved: someone else's change shows.
        fakeHome.household = home(nil, 0.75)
        await household.load()
        XCTAssertEqual(household.household?.members.map(\.portion), [nil, 0.75])
    }

    /// The end of the first save mustn't let a third one run next to the second.
    func testPortionsStayOneAtATimeAfterThePlanIsRead() async {
        fakeHome.household = home(nil, nil)
        await household.load()
        let plan = Gate(), saving = Gate(), reads = Counter()
        household.onPortionsSaved = { if reads.next() == 1 { await plan.wait() } }
        let first = Task { await household.setPortion(1.25, of: mihai) }
        await until { reads.count == 1 }
        fakeHome.whileWaiting = { await saving.wait() }
        let second = Task { await household.setPortion(1.5, of: mihai) }
        await until { self.fakeHome.savedPortions.count == 2 }
        plan.open()
        await first.value
        let third = Task { await household.setPortion(1.75, of: mihai) }
        await until { self.household.household?.members.last?.portion == 1.75 }
        for _ in 0..<100 { await Task.yield() }
        XCTAssertEqual(fakeHome.savedPortions.count, 2)
        saving.open()
        _ = await (second.value, third.value)
        XCTAssertEqual(fakeHome.savedPortions.map(\.portion), [1.25, 1.5, 1.75])
    }

    /// The first was saved, so the plan has other parts, although the second wasn't.
    func testThePlanIsReadWhenOnlyTheFirstPortionWasSaved() async {
        fakeHome.household = home(nil, nil)
        await household.load()
        let gate = Gate(), reads = Counter()
        household.onPortionsSaved = { _ = reads.next() }
        fakeHome.whileWaiting = { await gate.wait() }
        let first = Task { await household.setPortion(1.25, of: mihai) }
        await until { self.fakeHome.savedPortions.count == 1 }
        let second = Task { await household.setPortion(1.5, of: mihai) }
        await until { self.household.household?.members.last?.portion == 1.5 }
        fakeHome.whileWaiting = { @MainActor [fakeHome] in fakeHome.portionError = APIError.later(nil) }
        gate.open()
        _ = await (first.value, second.value)
        XCTAssertEqual(household.household?.members.map(\.portion), [nil, 1.25])
        XCTAssertEqual(household.failure?.action, .portion)
        XCTAssertEqual(reads.count, 1)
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

    /// Someone left, and the household is read again: a tap meanwhile is for somebody else.
    func testATapWhileTheHouseholdIsReadIsSentToo() async {
        fakeHome.household = home(nil, 1.5)
        await household.load()
        let gate = Gate()
        fakeHome.portionError = APIError.refused(.gone)
        let calls = Counter()
        fakeHome.whileWaiting = { if calls.next() == 2 { await gate.wait() } }
        let first = Task { await household.setPortion(2, of: mihai) }
        await until { calls.count == 2 }
        fakeHome.portionError = nil
        let second = Task { await household.setPortion(0.75, of: ana) }
        await until { self.fakeHome.savedPortions.count == 2 }
        XCTAssertEqual(fakeHome.savedPortions.map(\.member), [mihai, ana])
        gate.open()
        _ = await (first.value, second.value)
        XCTAssertEqual(fakeHome.household?.members.first?.portion, 0.75)
    }

    func testThePlanIsReadWhenPeopleOrRecipesChange() {
        XCTAssertEqual(LiveTable.ofPlan, [.plan, .household, .recipes])
        XCTAssertEqual(Set(["meal_plan_entry", "member", "recipe"].compactMap(LiveTable.init)), LiveTable.ofPlan)
    }
}
