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
    /// The same, once, for reading the plan.
    var whileLoading: (@Sendable () async -> Void)?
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
        let answer = saved.filter { $0.place.day >= day }
        let hook = whileLoading
        whileLoading = nil
        await hook?()
        if let loadError { throw loadError }
        return answer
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

    func set(_ choices: [MealChoice]) async throws -> SavedChoices {
        if let saveError { throw saveError }
        self.choices.append(choices)
        func there(_ choice: MealChoice) -> PlannedMeal? { saved.first { $0.place == choice.slot.place } }
        let cooked = choices.filter { there($0)?.isCooked == true }.map(\.slot.place)
        let open = choices.filter { there($0)?.id == $0.slot.replaces && !cooked.contains($0.slot.place) }
        for choice in open { put(choice.slot, choice.variantID) }
        return open.reduce(into: SavedChoices(cooked: Set(cooked))) { $0.ids[$1.slot.place] = there($1)?.id }
    }

    func remove(_ ids: [PlannedMeal.ID]) async throws {
        if let saveError { throw saveError }
        saved.removeAll { ids.contains($0.id) }
    }

    var cookedError: Error?

    func setCooked(_ isCooked: Bool, _ id: PlannedMeal.ID) async throws {
        if let cookedError { throw cookedError }
        if let index = saved.firstIndex(where: { $0.id == id }) { saved[index].isCooked = isCooked }
    }
}

private extension MealSlot {
    init(replacing meal: PlannedMeal) { self.init(meal.place, replaces: meal.id, eaters: meal.eaters) }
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

    func testAnOlderAnswerDoesntReplaceANewerOne() async {
        fake.put(MealSlot(place(0, .dinner)), UUID())
        fake.whileLoading = { @MainActor [fake, model] in
            fake.saved = []
            await model.load()
        }
        await model.load()
        XCTAssertTrue(model.meals.isEmpty)
    }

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
        model.members = { [ana, mihai] }
        fake.answers = [.success(PlanResult(blocked: [blocked]))]
        model.plan([MealSlot(blocked.place)])
        await model.wait()
        XCTAssertTrue(model.meals.isEmpty)
        XCTAssertEqual(model.blocked, [blocked])
        model.planAgain(blocked, leavingOut: mihai)
        await model.wait()
        XCTAssertTrue(model.blocked.isEmpty)
        XCTAssertEqual(model.meals[0].eaters, [ana])
    }

    func testABlockedMealKeepsWhoOnlyItsChecksName() async {
        let ana = UUID(), joined = UUID(), gone = UUID()
        let blocked = BlockedMeal(
            place: place(0, .dinner), title: "Tort", checks: [FakeRecipeService.nuts(joined)], eaters: [ana, joined, gone])
        let mihai = UUID()
        var home: Set = [ana, mihai]
        model.members = { home }
        model.reloadMembers = { home.insert(joined) }
        model.planAgain(blocked, leavingOut: mihai)
        await model.wait()
        XCTAssertEqual(fake.requests.last?.eaters, [ana, joined])
        home = [ana, mihai]
        model.planAgain(blocked, leavingOut: joined)
        await model.wait()
        XCTAssertEqual(fake.requests.last?.eaters, [ana, mihai], "Left out by name, so not new")
    }

    func testWhoJoinsBeforeABlockedMealIsPlannedAgainCounts() async {
        let ana = UUID(), mihai = UUID(), dan = UUID(), ioana = UUID()
        var home: Set = [ana, mihai, dan]
        model.members = { home }
        // Dan was left out when it was asked for.
        let blocked = BlockedMeal(place: place(0, .dinner), title: "Tort", checks: [FakeRecipeService.nuts(mihai)], eaters: [ana, mihai])
        fake.answers = [.success(PlanResult(blocked: [blocked])), .success(PlanResult(blocked: [blocked]))]
        model.plan([MealSlot(blocked.place, eaters: [ana, mihai])])
        await model.wait()
        home.insert(ioana)
        model.planAgain(model.blocked[0])
        await model.wait()
        XCTAssertEqual(fake.requests.last?.eaters, [ana, mihai, ioana])
        model.planAgain(model.blocked[0], leavingOut: mihai)
        await model.wait()
        XCTAssertEqual(fake.requests.last?.eaters, [ana, ioana])
    }

    // MARK: Someone joined whom this phone doesn't know yet

    func testWhoJoinedCountsInAPlanForChosenPeople() async {
        let ana = UUID(), mihai = UUID(), ioana = UUID()
        var home: Set = [ana, mihai]
        model.members = { home }
        model.reloadMembers = { home.insert(ioana) }
        // Mihai is unticked.
        model.plan([MealSlot(place(0, .lunch), eaters: [ana])])
        await model.wait()
        XCTAssertEqual(fake.requests.map(\.eaters), [[ana, ioana]])
        // Known by now, and unticked too.
        model.plan([MealSlot(place(0, .dinner), eaters: [ana])])
        await model.wait()
        XCTAssertEqual(fake.requests.last?.eaters, [ana])
    }

    func testAPlanForEveryoneDoesntReadTheHousehold() async {
        var reads = 0
        model.reloadMembers = { reads += 1 }
        model.plan([MealSlot(place(0, .lunch))])
        await model.wait()
        XCTAssertEqual(reads, 0, "The server knows best who that is")
        XCTAssertEqual(fake.requests.count, 1)
    }

    func testNothingIsPlannedForChosenPeopleWhenTheHouseholdCantBeRead() async {
        let ana = UUID(), mihai = UUID(), ioana = UUID()
        var home: Set = [ana, mihai]
        model.members = { home }
        model.reloadMembers = { throw URLError(.notConnectedToInternet) }
        model.plan([MealSlot(place(0, .lunch), eaters: [ana])])
        await model.wait()
        XCTAssertTrue(fake.requests.isEmpty)
        XCTAssertEqual(model.job?.status, .failed(.offline))
        XCTAssertEqual(outcomes.last?.failure, .offline)
        model.reloadMembers = { home.insert(ioana) }
        model.retry()
        await model.wait()
        XCTAssertEqual(fake.requests.map(\.eaters), [[ana, ioana]])
        XCTAssertNil(model.job)
    }

    func testWhoJoinsBeforeTryAgainCountsAndIsAskedForAnew() async {
        let ana = UUID(), mihai = UUID(), ioana = UUID()
        var home: Set = [ana, mihai]
        model.members = { home }
        fake.answers = [.failure(AIFailure.interrupted), .failure(AIFailure.interrupted)]
        model.plan([MealSlot(place(0, .lunch), eaters: [ana])])
        await model.wait()
        model.retry()
        await model.wait()
        XCTAssertEqual(fake.calls[0], fake.calls[1], "The same people: the same request")
        // Offline: the first request may still be running, and stays known.
        model.reloadMembers = { throw URLError(.notConnectedToInternet) }
        model.retry()
        await model.wait()
        XCTAssertTrue(fake.stopped.isEmpty)
        model.reloadMembers = { home.insert(ioana) }
        model.retry()
        await model.wait()
        XCTAssertEqual(fake.requests.map(\.eaters), [[ana], [ana], [ana, ioana]])
        XCTAssertNotEqual(fake.calls[2], fake.calls[0], "The server refuses other people under the same id")
        XCTAssertEqual(fake.stopped, [fake.calls[0]], "Or both would plan the same meal")
    }

    func testABlockedMealIsntSentForWhoLeft() async {
        let ana = UUID(), mihai = UUID(), gone = UUID()
        model.members = { [ana, mihai] }
        model.gone = { [gone] }
        let blocked = BlockedMeal(
            place: place(0, .dinner), title: "Tort", checks: [FakeRecipeService.nuts(mihai), FakeRecipeService.nuts(gone)], eaters: [ana, mihai, gone])
        model.planAgain(blocked, leavingOut: mihai)
        await model.wait()
        XCTAssertEqual(fake.requests.last?.eaters, [ana])
    }

    /// Without allergies there is no check that names them.
    func testAMealForSomeoneNewReadsTheHousehold() async {
        let ana = UUID(), mihai = UUID(), joined = UUID(), gone = UUID()
        var home: Set = [ana, mihai], reads = 0
        model.members = { home }
        model.reloadMembers = { (home, reads) = ([ana, mihai, joined], reads + 1) }
        fake.put(MealSlot(place(0, .dinner), eaters: [ana, joined, gone]), UUID())
        await model.load()
        model.planAgain(model.meals)
        await model.wait()
        XCTAssertEqual(fake.requests.last?.eaters, [ana, joined])
        // The same for one that isn't in the plan.
        home = [ana, mihai]
        fake.saved = []
        fake.answers = [.success(PlanResult(blocked: [
            BlockedMeal(place: place(0, .lunch), title: "Tort", checks: [FakeRecipeService.nuts(mihai)], eaters: [ana, mihai, joined]),
        ]))]
        model.plan([MealSlot(place(0, .lunch))])
        await model.wait()
        model.planAgain(model.blocked[0], leavingOut: mihai)
        await model.wait()
        XCTAssertEqual(fake.requests.last?.eaters, [ana, joined])
        reads = 0
        fake.saved = []
        fake.put(MealSlot(place(0, .dinner), eaters: [ana]), UUID())
        await model.load()
        XCTAssertEqual(reads, 0, "Only when there is someone new")
    }

    // MARK: Warnings where a recipe is planned

    private let ana = UUID(), mihai = UUID()
    private var home: HouseholdInfo {
        HouseholdInfo(id: UUID(), name: "P", members: [
            HouseholdMember(userID: ana, displayName: "Ana", role: .owner), HouseholdMember(userID: mihai, displayName: "Mihai", role: .member),
        ], currentUserID: ana)
    }

    private func withNuts() -> Recipe {
        var pie = FakeRecipeService.recipe("Pie")
        pie.variants[0].current.checks = [FakeRecipeService.nuts(mihai)]
        return pie
    }

    func testPickARecipeWarnsForThoseWhoEatTheMeal() {
        var soup = FakeRecipeService.recipe("Soup")
        soup.variants[0].isFavourite = true
        let pie = withNuts()
        func warned(_ eaters: Set<UUID>?) -> [Bool] {
            PickRecipeSheet.Option.all(of: [pie, soup], for: MealSlot(place(0, .dinner), eaters: eaters), in: home).map { $0.check.planQuestion != nil }
        }
        XCTAssertEqual(warned(nil), [false, true], "Favourites first")
        XCTAssertEqual(warned([ana, mihai]), [false, true])
        XCTAssertEqual(warned([ana]), [false, false])
    }

    func testThePlansRowsWarnForThoseWhoEatTheMeal() {
        let pie = withNuts()
        model.members = { [ana, mihai] in [ana, mihai] }
        func notices(_ eaters: Set<UUID>?, _ variant: RecipeVariant?) -> Int {
            let meal = PlannedMeal(id: UUID(), place: place(0, .dinner), variantID: variant?.id, servings: 2, eaters: eaters)
            return model.check(PlannedDish(
                meal: meal, recipe: pie, variant: variant, content: nil, stock: nil, expiring: [], mayGoOff: []), in: home).notices.count
        }
        XCTAssertEqual(notices(nil, pie.variants[0]), 1)
        XCTAssertEqual(notices([mihai], pie.variants[0]), 1)
        XCTAssertEqual(notices([ana], pie.variants[0]), 0)
        XCTAssertEqual(notices(nil, nil), 0, "Its recipe was deleted")
    }

    func testAddToPlanAsksForThoseWhoEatTheRecipe() {
        let pie = withNuts(), recipes = RecipesModel(service: FakeRecipeService())
        recipes.members = { [ana, mihai] in [ana, mihai] }
        func question() -> String? { recipes.check(pie.variants[0], of: pie.id, in: home).planQuestion }
        XCTAssertNotNil(question())
        recipes.leaveOut(mihai, of: pie.id)
        XCTAssertNil(question())
    }

    func testAnOlderVersionWarnsForTheWholeHousehold() {
        let version = withNuts().variants[0].current
        XCTAssertEqual(version.check(in: home).warnings.map(\.id), [mihai])
        XCTAssertEqual(version.check(in: home).eating.map(\.id), [ana, mihai])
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

    func testUndoBringsCookedMealsBackAsCooked() async {
        fake.put(MealSlot(place(0, .lunch)), UUID())
        fake.put(MealSlot(place(0, .dinner)), UUID())
        fake.saved[0].isCooked = true
        await model.load()
        let before = model.meals
        _ = await model.remove(before)
        XCTAssertTrue(fake.saved.isEmpty)
        let worked = await model.putBack(before)
        XCTAssertTrue(worked)
        XCTAssertEqual(model.meals.map(\.variantID), before.map(\.variantID))
        XCTAssertEqual(model.meals.map(\.isCooked), [true, false])
        XCTAssertEqual(fake.saved.map(\.isCooked), [true, false])
    }

    func testUndoTriedAgainOnlyDoesWhatIsLeft() async {
        fake.put(MealSlot(place(0, .lunch)), UUID())
        fake.saved[0].isCooked = true
        await model.load()
        let before = model.meals
        _ = await model.remove(before)
        fake.cookedError = URLError(.timedOut)
        let failed = await model.putBack(before)
        XCTAssertFalse(failed)
        fake.cookedError = nil
        let worked = await model.putBack(before)
        XCTAssertTrue(worked)
        XCTAssertEqual(fake.choices.count, 1, "The meal was back already")
        XCTAssertEqual(model.meals.map(\.isCooked), [true])
        XCTAssertTrue(outcomes.isEmpty, "Nobody else changed it")
    }

    func testUndoKeepsWhatSomeoneElsePlannedMeanwhile() async {
        fake.put(MealSlot(place(0, .lunch)), UUID())
        await model.load()
        let before = model.meals
        _ = await model.remove(before)
        fake.put(MealSlot(place(0, .lunch)), UUID())
        let theirs = fake.saved
        _ = await model.putBack(before)
        XCTAssertEqual(model.meals, theirs)
        XCTAssertEqual(outcomes.last?.result.kept, [place(0, .lunch)])
    }

    /// The reminder's button can open the app, before the plan is there.
    func testTheSetupAskedForByAReminderOpensOnceThePlanHasLoaded() async {
        fake.put(MealSlot(place(0, .dinner)), UUID())
        model.start(with: ["Spanac"])
        XCTAssertFalse(model.isChangingDays)
        await model.load()
        XCTAssertTrue(model.isChangingDays)
        XCTAssertEqual(model.foods, ["Spanac"])
        model.isChangingDays = false
        await model.load()
        XCTAssertFalse(model.isChangingDays, "Once")
        model.start(with: ["Unt"])
        XCTAssertTrue(model.isChangingDays, "At once when the plan is there")
    }

    func testAnEmptyPlanNeedsNoSheetForTheSetup() async {
        model.start(with: ["Spanac"])
        await model.load()
        XCTAssertFalse(model.isChangingDays)
        fake.put(MealSlot(place(0, .dinner)), UUID())
        await model.load()
        XCTAssertFalse(model.isChangingDays)
    }

    func testAFailureKnowsWhetherSomethingWasSaved() async {
        fake.answers = [.failure(AIFailure.unavailable)]
        model.plan([MealSlot(place(0, .lunch))])
        await model.wait()
        XCTAssertEqual(model.job?.mayHaveSaved, false)
        fake.answers = [.failure(APIError.unreadable)]
        model.plan([MealSlot(place(0, .lunch))])
        await model.wait()
        XCTAssertEqual(model.job?.mayHaveSaved, true, "It answered, so it may be saved")
        // Two requests, as different people eat them.
        fake.answers = [.success(PlanResult(planned: [place(0, .lunch)])), .failure(AIFailure.unavailable), .failure(AIFailure.unavailable)]
        model.plan([MealSlot(place(0, .lunch)), MealSlot(place(0, .dinner), eaters: [UUID()])])
        await model.wait()
        XCTAssertEqual(model.job?.mayHaveSaved, true)
        model.retry()
        await model.wait()
        XCTAssertEqual(model.job?.mayHaveSaved, true, "Still, after another try")
        fake.answers = [.failure(AIFailure.interrupted)]
        model.plan([MealSlot(place(1, .lunch))])
        await model.wait()
        XCTAssertEqual(model.job?.mayHaveSaved, true, "Nobody knows")
    }

    func testCookingMarksTheNextMealWithThatRecipe() async throws {
        let variant = UUID()
        fake.put(MealSlot(place(0, .dinner)), variant)
        fake.put(MealSlot(place(1, .dinner)), variant)
        await model.load()
        XCTAssertNil(model.nextToCook(UUID()))
        try await model.setCooked(true, XCTUnwrap(model.nextToCook(variant)).id)
        XCTAssertEqual(model.meals.map(\.isCooked), [true, false])
        XCTAssertTrue(fake.saved[0].isCooked)
        XCTAssertEqual(model.nextToCook(variant), model.meals[1])
    }

    func testAMarkThatIsntSavedDoesntShow() async {
        fake.put(MealSlot(place(0, .dinner)), UUID())
        await model.load()
        fake.cookedError = URLError(.timedOut)
        let id = model.meals[0].id
        let error = await thrown { [model] in try await model.setCooked(true, id) }
        XCTAssertNotNil(error)
        XCTAssertEqual(model.meals.map(\.isCooked), [false])
    }

    // MARK: Who eats

    func testWhoLeftTheHouseholdIsntSentAnyMore() async {
        let ana = UUID(), gone = UUID()
        fake.put(MealSlot(place(0, .lunch), eaters: [ana, gone]), UUID())
        fake.put(MealSlot(place(0, .dinner), eaters: [gone]), UUID())
        await model.load()
        let before = model.meals
        XCTAssertEqual(model.eaters(of: before[0]), [ana, gone], "As long as the household isn't known")
        model.members = { [ana] }
        model.planAgain(before)
        await model.wait()
        XCTAssertEqual(fake.requests.flatMap(\.slots).map(\.eaters), [[ana], nil], "Everyone, when nobody is left")
        await model.load()
        fake.saved = []
        _ = await model.putBack(before)
        XCTAssertEqual(fake.choices.last?.map(\.slot.eaters), [[ana], nil])
        let blocked = BlockedMeal(place: place(1, .dinner), title: "Tort", checks: [], eaters: [ana, gone])
        model.planAgain(blocked)
        await model.wait()
        XCTAssertNil(fake.requests.last?.eaters, "Everyone who is left")
    }

    func testWhoJustJoinedStaysInTheirMeal() async throws {
        let ana = UUID(), joined = UUID(), gone = UUID()
        let recipeService = FakeRecipeService(), recipes = RecipesModel(service: recipeService)
        var pie = FakeRecipeService.recipe("Pie")
        pie.variants[0].current.checks = [FakeRecipeService.nuts(joined)]
        recipeService.saved = [pie]
        await recipes.load()
        var home: Set<UUID> = []
        recipes.members = { home }
        model.members = { recipes.knownPeople }
        fake.put(MealSlot(place(0, .dinner), eaters: [ana, joined, gone]), pie.variants[0].id)
        await model.load()
        let meal = try XCTUnwrap(model.meals.first)
        XCTAssertEqual(model.eaters(of: meal), [ana, joined, gone], "As long as the household isn't known")
        // The phone couldn't read the household since they joined.
        home = [ana]
        let info = HouseholdInfo(id: UUID(), name: "P", members: [HouseholdMember(userID: ana, displayName: "Ana", role: .owner)], currentUserID: ana)
        let check = AllergyCheck(pie.variants[0].current.checks, eaters: model.eaters(of: meal), in: info)
        XCTAssertEqual(check.warnings.map(\.id), [joined])
        XCTAssertEqual(model.slot(replacing: meal).eaters, [ana, joined], "Pick a recipe")
        model.planAgain([meal])
        await model.wait()
        XCTAssertEqual(fake.requests.last?.eaters, [ana, joined])
    }

    func testCookedMealsStayAndNobodyIsSaidToHaveChangedThem() async {
        fake.put(MealSlot(place(0, .dinner)), UUID())
        await model.load()
        let slot = model.slot(replacing: model.meals[0])
        fake.saved[0].isCooked = true
        let saved = await model.set([MealChoice(slot: slot, variantID: UUID(), servings: 2)])
        XCTAssertEqual(saved, .notAll)
        XCTAssertEqual(outcomes.last?.result, PlanResult(cooked: [slot.place]))
        let text = outcomes.last?.result.staysText
        XCTAssertEqual(text, String(localized: "\(1) meals are cooked already. Those stay.", bundle: .main))
        fake.answers = [.success(PlanResult(kept: [place(0, .lunch)], cooked: [slot.place]))]
        model.plan([MealSlot(place(0, .lunch)), slot])
        await model.wait()
        XCTAssertEqual(outcomes.last?.result, PlanResult(kept: [place(0, .lunch)], cooked: [slot.place]))
        XCTAssertNil(PlanResult(planned: [slot.place]).staysText)
    }

    func testStoppingShowsWhatAnEarlierRequestSaved() async {
        let calls = Counter()
        fake.whileWaiting = { if calls.next() == 2 { try await Task.sleep(for: .seconds(5)) } }
        model.plan([MealSlot(place(0, .lunch)), MealSlot(place(0, .dinner), eaters: [UUID()])])
        await until { self.fake.calls.count == 2 }
        XCTAssertTrue(model.meals.isEmpty)
        model.stop()
        await until { !self.model.meals.isEmpty }
        XCTAssertEqual(model.meals.map(\.place), [place(0, .lunch)])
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

    /// Noon.
    private var now: Date { today.date }

    private func food(_ name: String, _ amount: PantryAmount, _ day: Int?, isEstimated: Bool = false) -> PantryItem {
        PantryItem(id: UUID(), name: name, amount: amount, expiresOn: day.map { today.adding(days: $0) }, isEstimated: isEstimated)
    }

    private func recipe(_ title: String, _ ingredients: [(String, Double)]) -> Recipe {
        let content = RecipeContent(
            servings: 2, totalMinutes: 10,
            ingredients: ingredients.map { Ingredient(name: $0.0, quantity: $0.1, unit: "g", allergens: [], productID: nil) }, steps: [])
        return Recipe(id: UUID(), title: title, cover: 1, variants: [
            RecipeVariant(id: UUID(), name: "Original", current: RecipeVersion(id: UUID(), number: 1, content: content, createdBy: nil, createdAt: Date())),
        ])
    }

    private func meal(_ recipe: Recipe?, _ day: Int, _ meal: Meal = .dinner, cooked: Bool = false) -> PlannedMeal {
        PlannedMeal(
            id: UUID(), place: MealPlace(day: today.adding(days: day), meal: meal), variantID: recipe?.variants[0].id ?? UUID(), servings: 2,
            eaters: nil, isCooked: cooked)
    }

    func testEachMealCountsOnWhatTheOnesBeforeItLeave() {
        let pie = recipe("Pie", [("spanac", 300)])
        let pantry = [food("Spanac", .quantity(500, .g), 5), food("Unt", .quantity(200, .g), 6), food("Orez", .quantity(1, .kg), 90)]
        let stock = PlanStock([meal(pie, 0), meal(pie, 1)], recipes: [pie], pantry: pantry, now: now)
        XCTAssertEqual(stock.dishes.map { $0.stock?.ingredients[0].state }, [.have, .notEnough])
        XCTAssertEqual(stock.dishes[0].expiring, ["spanac"])
        XCTAssertEqual([stock.expiring, stock.used], [2, 1])
    }

    func testFoodThatIsOffByThenDoesNotCountNorDoesACookedMeal() {
        let pie = recipe("Pie", [("spanac", 300)])
        let pantry = [food("Spanac", .quantity(500, .g), 1)]
        let late = PlanStock([meal(pie, 2)], recipes: [pie], pantry: pantry, now: now)
        XCTAssertEqual(late.dishes[0].stock?.ingredients[0].state, .missing)
        let cooked = PlanStock([meal(pie, 0, cooked: true), meal(pie, 1)], recipes: [pie], pantry: pantry, now: now)
        XCTAssertNil(cooked.dishes[0].stock)
        XCTAssertEqual(cooked.dishes[1].stock?.ingredients[0].state, .have)
    }

    /// Bought today for Friday: it must not be missing again at once.
    func testFoodThatOnlyMayBeOffByThenIsNotBoughtAgain() {
        let pie = recipe("Pie", [("pui", 300), ("unt", 50)])
        let butter = food("Unt", .quantity(200, .g), 30)
        func stock(_ chicken: PantryItem, now: Date? = nil) -> PlanStock {
            PlanStock([meal(pie, 4)], recipes: [pie], pantry: [chicken, butter], now: now ?? self.now)
        }
        let estimated = stock(food("Pui", .quantity(500, .g), 3, isEstimated: true))
        XCTAssertTrue(estimated.needs.isEmpty)
        XCTAssertEqual(estimated.dishes[0].mayGoOff, ["pui"])
        XCTAssertEqual(estimated.dishes[0].expiring, [], "It isn't saved from going bad")
        XCTAssertEqual([estimated.expiring, estimated.used], [1, 0])
        let stated = stock(food("Pui", .quantity(500, .g), 3))
        XCTAssertEqual(stated.needs.map(\.name), ["pui"])
        XCTAssertEqual(stated.dishes[0].mayGoOff, [])
        let expired = stock(food("Pui", .quantity(500, .g), -1, isEstimated: true))
        XCTAssertEqual(expired.needs.map(\.name), ["pui"], "It is off already")
    }

    func testAMealThatIsOverNeedsNothingAndTakesNothing() {
        let pie = recipe("Pie", [("spanac", 300)])
        let meals = [meal(pie, 0, .lunch), meal(pie, 0, .dinner)], pantry = [food("Spanac", .quantity(300, .g), 5)]
        let noon = PlanStock(meals, recipes: [pie], pantry: pantry, now: now)
        XCTAssertEqual(noon.needs, [NeededFood(name: "spanac", quantity: 300, unit: .g)])
        let evening = PlanStock(
            meals, recipes: [pie], pantry: pantry, now: Calendar.current.date(bySettingHour: 20, minute: 0, second: 0, of: now)!)
        XCTAssertTrue(evening.needs.isEmpty)
        XCTAssertNil(evening.dishes[0].stock)
        XCTAssertEqual(evening.dishes[1].stock?.ingredients[0].state, .have)
        XCTAssertEqual(evening.daysToCook, 1)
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
        return PlanStock(recipes.enumerated().map { meal($1, $0) }, recipes: recipes, pantry: pantry, now: now).needs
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
        XCTAssertNil(PlanStock([meal(nil, 0)], recipes: [pie], pantry: [], now: now).dishes[0].recipe)
        XCTAssertNil(PlanStock([meal(pie, 0)], recipes: [pie], pantry: nil, now: now).dishes[0].stock)
    }
}
