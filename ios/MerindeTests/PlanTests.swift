import XCTest
@testable import Merinde

/// Scripted stand-in for the backend's plan. Without a script it plans every slot.
final class FakePlanService: PlanService, @unchecked Sendable {
    var saved: [PlannedMeal] = []
    var loadError: Error?
    var saveError: Error?
    /// The answers to `plan`, in order; then it plans what is asked.
    var answers: [Result<PlanResult, Error>] = []
    /// Runs while a call is "waiting on the network", before it answers.
    var whileWaiting: (@Sendable () async throws -> Void)?
    private(set) var requests: [PlanRequest] = []
    private(set) var choices: [[MealChoice]] = []

    private(set) var calls: [AICall] = []
    /// Calls given up, and whether they were still running.
    private(set) var stopped: [AICall] = []
    var stopWorks = true

    func stop(_ call: AICall) async throws -> Bool {
        stopped.append(call)
        return stopWorks
    }

    func meals(from day: Day) async throws -> [PlannedMeal] {
        if let loadError { throw loadError }
        return saved.filter { $0.place.day >= day }
    }

    func plan(_ request: PlanRequest, _ call: AICall) async throws -> PlanResult {
        requests.append(request)
        calls.append(call)
        try await whileWaiting?()
        if !answers.isEmpty { return try answers.removeFirst().get() }
        for slot in request.slots { put(slot, UUID()) }
        return PlanResult(planned: request.slots.map(\.place))
    }

    func put(_ slot: MealSlot, _ variant: UUID) {
        saved.removeAll { $0.place == slot.place }
        saved.append(PlannedMeal(id: UUID(), place: slot.place, variantID: variant, servings: 2, eaters: slot.eaters))
    }

    func set(_ choices: [MealChoice]) async throws -> [MealPlace] {
        if let saveError { throw saveError }
        self.choices.append(choices)
        let open = choices.filter { choice in saved.first { $0.place == choice.slot.place }?.id == choice.slot.replaces }
        for choice in open { put(choice.slot, choice.variantID) }
        return open.map(\.slot.place)
    }

    func remove(_ ids: [PlannedMeal.ID]) async throws {
        if let saveError { throw saveError }
        saved.removeAll { ids.contains($0.id) }
    }

    func setCooked(_ isCooked: Bool, _ id: PlannedMeal.ID) async throws {
        if let index = saved.firstIndex(where: { $0.id == id }) { saved[index].isCooked = isCooked }
    }
}

@MainActor
final class PlanModelTests: XCTestCase {
    private let fake = FakePlanService()
    private let suite = "plan-tests"
    private lazy var store = UserDefaults(suiteName: suite)!
    private lazy var model = PlanModel(service: fake, store: store)
    private var outcomes: [PlanOutcome] = []
    private let today = Day()

    override func setUp() async throws { model.onFinished = { [weak self] in self?.outcomes.append($0) } }
    override func tearDown() { UserDefaults().removePersistentDomain(forName: suite) }

    private func place(_ offset: Int, _ meal: Meal) -> MealPlace { MealPlace(day: today.adding(days: offset), meal: meal) }

    func testPlansTheMealsAndLoadsTheirRecipesFirst() async {
        var recipesLoadedWith: [Int] = []
        model.reloadRecipes = { [model] in recipesLoadedWith.append(model.meals.count) }
        model.plan([MealSlot(place(1, .dinner)), MealSlot(place(0, .dinner))], foods: ["Spanac", "Mărar"])
        XCTAssertTrue(model.isPlanning)
        XCTAssertEqual(model.days, [today, today.adding(days: 1)])
        await model.wait()
        XCTAssertNil(model.job)
        XCTAssertEqual(model.meals.map(\.place), [place(0, .dinner), place(1, .dinner)])
        XCTAssertEqual(recipesLoadedWith, [0])
        XCTAssertTrue(fake.requests[0].wish!.contains("Spanac"))
        XCTAssertEqual(outcomes.count, 1)
    }

    func testAMealWithARecipeThisPhoneDoesntKnowLoadsTheRecipes() async {
        let soup = UUID(), pie = UUID()
        var known: Set = [soup]
        var reloads = 0
        model.knowsRecipe = { known.contains($0) }
        model.reloadRecipes = { [model] in
            reloads += 1
            known.insert(pie)
            XCTAssertFalse(model.meals.contains { $0.variantID == pie }, "It never shows without its name")
        }
        fake.put(MealSlot(place(0, .lunch)), soup)
        await model.load()
        XCTAssertEqual(reloads, 0)
        fake.put(MealSlot(place(0, .dinner)), pie)
        await model.load()
        XCTAssertEqual(reloads, 1)
        XCTAssertEqual(model.meals.count, 2)
        // A deleted one has no variant, and isn't looked for.
        fake.saved[0] = PlannedMeal(id: UUID(), place: place(0, .lunch), variantID: nil, servings: nil, eaters: nil)
        await model.load()
        XCTAssertEqual(reloads, 1)
    }

    func testPlanningAMealAgainKeepsTheOthersAndWhoEatsThem() async {
        fake.put(MealSlot(place(0, .lunch), eaters: [UUID()]), UUID())
        fake.put(MealSlot(place(0, .dinner)), UUID())
        await model.load()
        let (lunch, dinner) = (model.meals[0], model.meals[1])
        model.planAgain([lunch])
        await model.wait()
        XCTAssertEqual(fake.requests, [PlanRequest(slots: [MealSlot(replacing: lunch)], preferFavourites: false, wish: nil)])
        XCTAssertEqual(model.meals[1], dinner)
        XCTAssertNotEqual(model.meals[0].id, lunch.id)
        XCTAssertEqual(model.meals[0].eaters, lunch.eaters)
        // A day with different people is asked in two goes, so nobody's allergy counts for the wrong meal.
        model.planAgain(model.meals)
        await model.wait()
        XCTAssertEqual(fake.requests.dropFirst().map(\.slots.count), [1, 1])
        XCTAssertEqual(outcomes.last?.result.planned.count, 2)
    }

    func testAFailureKeepsThePlanAndCanBeTriedAgain() async {
        fake.put(MealSlot(place(0, .dinner)), UUID())
        await model.load()
        let before = model.meals
        fake.answers = [.failure(AIFailure.unusableAnswer)]
        model.planAgain(before)
        await model.wait()
        XCTAssertEqual(model.job?.status, .failed(.unusableAnswer))
        XCTAssertEqual(model.meals, before)
        model.retry()
        await model.wait()
        XCTAssertNil(model.job)
        XCTAssertNotEqual(model.meals[0].id, before[0].id)
    }

    /// The server gives its answer again for the same call, so nothing is planned twice.
    func testALostAnswerIsAskedForAgainWithTheSameCall() async {
        let slot = MealSlot(place(0, .dinner)), other = MealSlot(place(0, .lunch), eaters: [UUID()])
        fake.answers = [.success(PlanResult(planned: [slot.place])), .failure(AIFailure.interrupted)]
        fake.whileWaiting = { [fake] in fake.put(other, UUID()) }
        model.plan([slot, other], foods: ["Spanac"])
        await model.wait()
        XCTAssertEqual(model.job?.status, .failed(.interrupted))
        XCTAssertEqual(model.job?.slots, [other], "Only what has no answer")
        XCTAssertEqual(model.meals.count, 1, "What was saved shows all the same")
        fake.answers = [.success(PlanResult(planned: [other.place]))]
        model.retry()
        await model.wait()
        XCTAssertNil(model.job)
        XCTAssertEqual(fake.calls.count, 3)
        XCTAssertEqual(fake.calls[1], fake.calls[2])
        XCTAssertEqual(fake.requests[1], fake.requests[2])
        XCTAssertNotEqual(fake.calls[0], fake.calls[1])
        XCTAssertTrue(fake.stopped.isEmpty)
    }

    func testALongListOfFoodsStaysWithinTheLimit() async {
        model.plan([MealSlot(place(0, .dinner))], foods: (1...30).map { "Mâncare cu un nume destul de lung \($0)" })
        await model.wait()
        let wish = fake.requests[0].wish ?? ""
        XCTAssertTrue(wish.contains("lung 1"))
        XCTAssertLessThanOrEqual(wish.unicodeScalars.count, 500)
    }

    func testAnAllergyIsShownAndNotPlanned() async {
        let ana = UUID(), mihai = UUID()
        let blocked = BlockedMeal(
            place: place(0, .dinner), title: "Tort", checks: [MemberCheck(userID: mihai, conflicts: [
                AllergyConflict(allergy: "nuts", allergen: "nuts", ingredient: 0, step: nil, text: "nuci"),
            ])], eaters: [ana, mihai])
        fake.answers = [.success(PlanResult(blocked: [blocked]))]
        model.plan([MealSlot(blocked.place)])
        await model.wait()
        XCTAssertTrue(model.meals.isEmpty)
        XCTAssertEqual(model.blocked, [blocked])
        model.planAgain(blocked, eaters: [ana])
        await model.wait()
        XCTAssertTrue(model.blocked.isEmpty)
        XCTAssertEqual(model.meals[0].eaters, [ana])
    }

    func testStoppingLeavesThePlanAlone() async {
        fake.whileWaiting = { try await Task.sleep(for: .seconds(5)) }
        model.plan([MealSlot(place(0, .dinner))])
        await until { !self.fake.calls.isEmpty }
        // It was done already.
        fake.stopWorks = false
        fake.put(MealSlot(place(0, .dinner)), UUID())
        model.stop()
        XCTAssertFalse(model.isPlanning)
        XCTAssertTrue(outcomes.isEmpty)
        await until { !self.model.meals.isEmpty }
        XCTAssertEqual(fake.stopped, fake.calls)
        XCTAssertEqual(model.meals.count, 1, "What was saved shows")
    }

    func testPickingARecipeKeepsWhatSomeoneElseChanged() async {
        fake.put(MealSlot(place(0, .dinner)), UUID())
        await model.load()
        let seen = model.meals[0]
        fake.put(MealSlot(place(0, .dinner)), UUID())
        let theirs = fake.saved[0]
        let saved = await model.set([MealChoice(slot: MealSlot(replacing: seen), variantID: UUID(), servings: 2)])
        XCTAssertEqual(saved, .notAll)
        XCTAssertEqual(model.meals, [theirs])
        XCTAssertEqual(outcomes.last?.result.kept, [seen.place])
    }

    func testRemovingIsShownAtOnceAndComesBackWhenItFails() async {
        fake.put(MealSlot(place(0, .dinner)), UUID())
        await model.load()
        let meal = model.meals[0]
        fake.saveError = URLError(.timedOut)
        let failed = await model.remove([meal])
        XCTAssertFalse(failed)
        XCTAssertEqual(model.meals, [meal])
        fake.saveError = nil
        let worked = await model.remove([meal])
        XCTAssertTrue(worked)
        XCTAssertTrue(model.meals.isEmpty)
    }

    func testCookingMarksTheNextMealWithThatRecipe() async {
        let variant = UUID()
        fake.put(MealSlot(place(0, .dinner)), variant)
        fake.put(MealSlot(place(1, .dinner)), variant)
        await model.load()
        let first = await model.cooked(variant)
        XCTAssertEqual(first, model.meals[0].id)
        XCTAssertEqual(model.meals.map(\.isCooked), [true, false])
        XCTAssertTrue(fake.saved[0].isCooked)
        let other = await model.cooked(UUID())
        XCTAssertNil(other)
    }

    func testTheSetupIsRememberedAndSkipsWhatIsOverOrPlanned() {
        model.setup.days = 2
        let friday = Day("2026-10-30")!, saturday = friday.adding(days: 1)
        model.setup.toggle(MealPlace(day: saturday, meal: .breakfast))
        let again = PlanModel(service: fake, store: store).setup
        XCTAssertEqual(again, model.setup)
        let evening = Calendar.current.date(bySettingHour: 18, minute: 0, second: 0, of: friday.date)!
        XCTAssertEqual(
            again.places(from: friday, now: evening, taken: [MealPlace(day: saturday, meal: .lunch)]),
            [
                MealPlace(day: friday, meal: .dinner), MealPlace(day: saturday, meal: .breakfast), MealPlace(day: saturday, meal: .dinner),
            ])
    }
}

final class PlanStockTests: XCTestCase {
    private let today = Day("2026-10-30")!

    private func food(_ name: String, _ amount: PantryAmount, _ day: Int?) -> PantryItem {
        PantryItem(id: UUID(), name: name, amount: amount, expiresOn: day.map { today.adding(days: $0) }, isEstimated: false)
    }

    private func recipe(_ title: String, _ ingredients: [(String, Double)]) -> Recipe {
        let content = RecipeContent(
            servings: 2, totalMinutes: 10,
            ingredients: ingredients.map { Ingredient(name: $0.0, quantity: $0.1, unit: "g", allergens: [], productID: nil) }, steps: [])
        return Recipe(id: UUID(), title: title, cover: 1, variants: [
            RecipeVariant(id: UUID(), name: "Original", current: RecipeVersion(id: UUID(), number: 1, content: content, createdBy: nil, createdAt: Date())),
        ])
    }

    private func meal(_ recipe: Recipe?, _ day: Int, cooked: Bool = false) -> PlannedMeal {
        PlannedMeal(
            id: UUID(), place: MealPlace(day: today.adding(days: day), meal: .dinner), variantID: recipe?.variants[0].id ?? UUID(), servings: 2,
            eaters: nil, isCooked: cooked)
    }

    func testEachMealCountsOnWhatTheOnesBeforeItLeave() {
        let pie = recipe("Pie", [("spanac", 300)])
        let pantry = [food("Spanac", .quantity(500, .g), 5), food("Unt", .quantity(200, .g), 6), food("Orez", .quantity(1, .kg), 90)]
        let stock = PlanStock([meal(pie, 0), meal(pie, 1)], recipes: [pie], pantry: pantry, today: today)
        XCTAssertEqual(stock.dishes.map { $0.stock?.ingredients[0].state }, [.have, .notEnough])
        XCTAssertEqual(stock.dishes[0].expiring, ["spanac"])
        XCTAssertEqual([stock.expiring, stock.used], [2, 1])
    }

    func testFoodThatIsOffByThenDoesNotCountNorDoesACookedMeal() {
        let pie = recipe("Pie", [("spanac", 300)])
        let pantry = [food("Spanac", .quantity(500, .g), 1)]
        let late = PlanStock([meal(pie, 2)], recipes: [pie], pantry: pantry, today: today)
        XCTAssertEqual(late.dishes[0].stock?.ingredients[0].state, .missing)
        let cooked = PlanStock([meal(pie, 0, cooked: true), meal(pie, 1)], recipes: [pie], pantry: pantry, today: today)
        XCTAssertNil(cooked.dishes[0].stock)
        XCTAssertEqual(cooked.dishes[1].stock?.ingredients[0].state, .have)
    }

    private func needs(_ meals: [[(String, Double?, String?)]], _ pantry: [PantryItem] = []) -> [NeededFood] {
        let recipes = meals.map { ingredients in
            var recipe = recipe("R", [])
            let content = RecipeContent(
                servings: 2, totalMinutes: 10,
                ingredients: ingredients.map { Ingredient(name: $0.0, quantity: $0.1, unit: $0.2, allergens: [], productID: nil) }, steps: [])
            recipe.variants[0].current = RecipeVersion(id: UUID(), number: 1, content: content, createdBy: nil, createdAt: Date())
            return recipe
        }
        return PlanStock(recipes.enumerated().map { meal($1, $0) }, recipes: recipes, pantry: pantry, today: today).needs
    }

    func testNeedsAreAddedUpOverThePlanAndRoundedAfter() {
        let half: [(String, Double?, String?)] = [("ceapă", 0.5, "pc"), ("faina", 400, "g")]
        XCTAssertEqual(
            needs([half, half, [("Ceapa", 0.5, nil), ("făină", 0.7, "kg")]]),
            [NeededFood(name: "ceapă", quantity: 2, unit: .pc), NeededFood(name: "faina", quantity: 1.5, unit: .kg)])
    }

    func testNeedsCountThePantryOnce() {
        let pie: [(String, Double?, String?)] = [("spanac", 300, "g")]
        XCTAssertEqual(needs([pie, pie], [food("Spanac", .quantity(500, .g), 5)]), [NeededFood(name: "spanac", quantity: 100, unit: .g)])
        XCTAssertEqual(needs([pie], [food("Spanac", .quantity(500, .g), 5)]), [])
    }

    func testNeedsInUnitsNobodyBuysOrCanCompare() {
        XCTAssertEqual(needs([[("usturoi", 2, "clove")], [("usturoi", 1, "pc")]]), [NeededFood(name: "usturoi", quantity: 2, unit: .pc)])
        XCTAssertEqual(needs([[("ulei", 2, "tbsp")], [("ulei", 1, "tbsp")]]), [NeededFood(name: "ulei")])
        XCTAssertEqual(needs([[("ulei", 2, "tbsp")], [("ulei", 0.2, "l")]]), [NeededFood(name: "ulei", quantity: 230, unit: .ml)])
        XCTAssertEqual(needs([[("fasole", 2, "can")], [("fasole", 200, "g")]]), [NeededFood(name: "fasole")])
        XCTAssertEqual(needs([[("lapte", 1, "l"), ("lapte", 500, "ml")]]), [NeededFood(name: "lapte", quantity: 1.5, unit: .l)])
    }

    func testADeletedRecipeAndAnUnknownPantry() {
        let pie = recipe("Pie", [("spanac", 300)])
        XCTAssertNil(PlanStock([meal(nil, 0)], recipes: [pie], pantry: [], today: today).dishes[0].recipe)
        XCTAssertNil(PlanStock([meal(pie, 0)], recipes: [pie], pantry: nil, today: today).dishes[0].stock)
    }
}
