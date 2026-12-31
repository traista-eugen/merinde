import XCTest
@testable import Merinde

/// Scripted stand-in for the backend's plan. Without a script it plans every slot.
final class FakePlanService: PlanService, @unchecked Sendable {
    var saved: [PlannedMeal] {
        get { sample.meals }
        set { sample.meals = newValue }
    }
    /// As the server changes them.
    var sample = SampleMeals()
    var loadError: Error?
    var saveError: Error?
    /// The next change is saved, but nobody hears of it.
    var losesAnswer = false
    /// The answers to `plan`, in order; then it plans what is asked.
    var answers: [Result<PlanResult, Error>] = []
    /// Runs while a call is "waiting on the network", before it answers.
    var whileWaiting: (@Sendable () async throws -> Void)?
    /// The same, once, for reading the plan.
    var whileLoading: (@Sendable () async -> Void)?
    private(set) var requests: [PlanRequest] = []
    private(set) var choices: [[MealChoice]] = []

    private(set) var reads = 0
    private(set) var calls: [AICall] = []
    /// Calls given up, and whether they were still running.
    private(set) var stopped: [AICall] = []
    var stopWorks = true

    func stop(_ call: AICall) async throws -> Bool {
        stopped.append(call)
        return stopWorks
    }

    func meals(from day: Day) async throws -> [PlannedMeal] {
        reads += 1
        sample.workOut()
        let answer = saved.filter { $0.place.day >= day }
        let hook = whileLoading
        whileLoading = nil
        await hook?()
        // As a request does whose task was cancelled.
        try Task.checkCancellation()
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

    /// Keeps the time and the cook of what was there, as the server does.
    func put(_ slot: MealSlot, _ variant: UUID, _ timing: MealTiming? = nil) {
        let timing = timing ?? saved.first { $0.place == slot.place }?.timing ?? MealTiming()
        saved.removeAll { $0.place == slot.place }
        saved.append(PlannedMeal(id: UUID(), place: slot.place, variantID: variant, servings: 2, leftOut: slot.leftOut, timing: timing))
    }

    func set(_ choices: [MealChoice]) async throws -> SavedChoices {
        if let saveError { throw saveError }
        self.choices.append(choices)
        var cooked: Set<MealPlace> = [], done: Set<MealPlace> = []
        for choice in choices {
            switch sample.put(choice) {
            case nil: done.insert(choice.slot.place)
            case "cooked": cooked.insert(choice.slot.place)
            default: break
            }
        }
        var answer = sample.saved(done)
        answer.cooked = cooked
        if losesAnswer {
            losesAnswer = false
            throw URLError(.networkConnectionLost)
        }
        return answer
    }

    func remove(_ ids: [PlannedMeal.ID]) async throws {
        try await whileWaiting?()
        if let saveError { throw saveError }
        sample.remove(ids)
    }

    private(set) var timings: [TimingChange] = []

    func setTiming(_ change: TimingChange, _ id: PlannedMeal.ID) async throws {
        timings.append(change)
        try await whileWaiting?()
        if let saveError { throw saveError }
        sample.setTiming(change, id)
    }

    var cookedError: Error?
    /// How many of the next marks are refused as gone.
    var refusals = 0

    private(set) var cookings: [(isCooked: Bool, servings: Int?)] = []

    func setCooked(_ isCooked: Bool, servings: Int?, _ id: PlannedMeal.ID) async throws -> PlannedMeal {
        if let cookedError { throw cookedError }
        if refusals > 0 {
            refusals -= 1
            throw APIError.refused(.gone)
        }
        cookings.append((isCooked, servings))
        return try found(sample.setCooked(isCooked, servings: servings, id))
    }

    /// Who is signed in on this phone.
    var me = UUID()
    private(set) var parts: [Double?] = []

    func setPart(_ size: Double?, _ id: PlannedMeal.ID) async throws -> PlannedMeal {
        parts.append(size)
        try await whileWaiting?()
        if let saveError { throw saveError }
        return try found(sample.setPart(size, of: me, id))
    }

    private func found(_ meal: PlannedMeal?) throws -> PlannedMeal {
        guard let meal else { throw APIError.refused(.gone) }
        return meal
    }
}

private extension MealSlot {
    init(replacing meal: PlannedMeal) { self.init(meal.place, replaces: [meal.id], leftOut: meal.leftOut) }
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
        fake.saved[0] = PlannedMeal(id: UUID(), place: place(0, .lunch), variantID: nil, servings: nil)
        await model.load()
        XCTAssertEqual(reloads, 1)
    }

    func testPlanningAMealAgainKeepsTheOthersAndWhoEatsThem() async {
        fake.put(MealSlot(place(0, .lunch), leftOut: [UUID()]), UUID())
        fake.put(MealSlot(place(0, .dinner)), UUID())
        await model.load()
        let (lunch, dinner) = (model.meals[0], model.meals[1])
        model.planAgain([lunch])
        await model.wait()
        XCTAssertEqual(fake.requests, [PlanRequest(slots: [MealSlot(replacing: lunch)], preferFavourites: false, wish: nil)])
        XCTAssertEqual(model.meals[1], dinner)
        XCTAssertNotEqual(model.meals[0].id, lunch.id)
        XCTAssertEqual(model.meals[0].leftOut, lunch.leftOut)
        XCTAssertFalse(lunch.leftOut.isEmpty)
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
        let slot = MealSlot(place(0, .dinner)), away: Set = [UUID()]
        let other = MealSlot(place(0, .lunch), leftOut: away), blocked = MealSlot(place(1, .lunch), leftOut: away)
        fake.answers = [.success(PlanResult(planned: [slot.place])), .failure(AIFailure.interrupted)]
        fake.whileWaiting = { [fake] in fake.put(other, UUID()) }
        model.plan([slot, other, blocked], foods: ["Spanac"])
        await model.wait()
        XCTAssertEqual(model.job?.status, .failed(.interrupted))
        XCTAssertEqual(model.job?.slots, [blocked], "Only what has no answer, and isn't there")
        XCTAssertEqual(model.meals.count, 1, "What was saved shows all the same")
        fake.answers = [.success(PlanResult(planned: [other.place], blocked: [cake(blocked.place)]))]
        model.retry()
        await model.wait()
        XCTAssertNil(model.job)
        XCTAssertEqual(model.blocked.map(\.place), [blocked.place], "What the lost answer said")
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
        let blocked = BlockedMeal(place: place(0, .dinner), dishes: [BlockedMeal.Dish(title: "Tort", checks: [MemberCheck(userID: mihai, conflicts: [
                AllergyConflict(allergy: "nuts", allergen: "nuts", ingredient: 0, step: nil, text: "nuci"),
            ])], eaters: [ana, mihai])])
        model.members = { [ana, mihai] }
        fake.answers = [.success(PlanResult(blocked: [blocked]))]
        model.plan([MealSlot(blocked.place)])
        await model.wait()
        XCTAssertTrue(model.meals.isEmpty)
        XCTAssertEqual(model.blocked, [blocked])
        model.planAgain(blocked, leavingOut: mihai)
        await model.wait()
        XCTAssertTrue(model.blocked.isEmpty)
        XCTAssertEqual(model.meals[0].leftOut, [mihai])
    }

    func testABlockedMealAgainLeavesOutOnlyThoseNamed() async {
        let ana = UUID(), mihai = UUID(), dan = UUID()
        let blocked = BlockedMeal(place: place(0, .dinner), dishes: [BlockedMeal.Dish(title: "Tort", checks: [FakeRecipeService.nuts(mihai)], eaters: [ana, mihai])])
        fake.answers = [.success(PlanResult(blocked: [blocked])), .success(PlanResult(blocked: [blocked]))]
        model.plan([MealSlot(blocked.place, leftOut: [dan])])
        await model.wait()
        model.planAgain(model.blocked[0])
        await model.wait()
        XCTAssertEqual(fake.requests.last?.leftOut, [dan], "The server counts whoever joined since")
        model.planAgain(model.blocked[0], leavingOut: mihai)
        await model.wait()
        XCTAssertEqual(fake.requests.last?.leftOut, [dan, mihai])
    }

    // MARK: Someone joined after the meal was planned

    func testWhoJoinsLaterEatsAPlannedMealUnlessItIsCooked() async throws {
        var home: Set = [ana, mihai]
        model.members = { home }
        let pie = withNuts(), cake = withNuts()
        fake.put(MealSlot(place(0, .lunch), leftOut: [ana]), pie.variants[0].id)
        fake.put(MealSlot(place(0, .dinner), leftOut: [mihai]), pie.variants[0].id)
        fake.saved.append(PlannedMeal(
            id: UUID(), place: place(1, .lunch), variantID: cake.variants[0].id, servings: 1, leftOut: [mihai], eaters: [ana], isCooked: true))
        await model.load()
        XCTAssertEqual(model.meals.map(model.eaters(of:)), [[mihai], [ana], [ana]])
        let dan = UUID()
        home.insert(dan)
        XCTAssertEqual(model.meals.map(model.eaters(of:)), [[mihai, dan], [ana, dan], [ana]])
        // The row warns.
        var nutty = pie
        nutty.variants[0].current.checks = [FakeRecipeService.nuts(mihai), FakeRecipeService.nuts(dan)]
        func warned(_ meal: PlannedMeal) -> [UUID] {
            model.check(PlannedDish(
                meal: meal, recipe: nutty, variant: nutty.variants[0], content: nil, stock: nil, expiring: [], mayGoOff: []), in: self.home).warnings.map(\.id)
        }
        XCTAssertEqual(model.meals.map(warned), [[mihai, dan], [dan], []])
        // Pick a recipe and Plan this meal again only name who was left out.
        XCTAssertEqual(model.slot(replacing: model.meals[1]).leftOut, [mihai])
        model.planAgain([model.meals[1]])
        await model.wait()
        XCTAssertEqual(fake.requests.last?.leftOut, [mihai])
    }

    func testNobodyIsLeftOutWhenNobodyWouldEat() async {
        model.members = { [mihai] in [mihai] }
        fake.put(MealSlot(place(0, .dinner), leftOut: [mihai]), UUID())
        await model.load()
        XCTAssertNil(model.eaters(of: model.meals[0]), "Everyone: the only one who ate it has left")
    }

    func testWhoLeftTheHouseholdIsntLeftOutAnyMore() async {
        fake.put(MealSlot(place(0, .dinner), leftOut: [mihai]), UUID())
        await model.load()
        let before = model.meals
        model.gone = { [mihai] in [mihai] }
        XCTAssertEqual(model.slot(replacing: before[0]).leftOut, [], "They count if they come back")
        _ = await model.remove(before)
        _ = await model.putBack(before)
        XCTAssertEqual(fake.choices.last?.map(\.slot.leftOut), [[]])
    }

    func testUndoKeepsWhoWasLeftOut() async {
        fake.put(MealSlot(place(0, .dinner), leftOut: [mihai]), UUID())
        await model.load()
        let before = model.meals
        _ = await model.remove(before)
        _ = await model.putBack(before)
        XCTAssertEqual(model.meals.map(\.leftOut), [[mihai]])
    }

    // MARK: Someone leaves the household

    func testEveryoneCountsInThePlanWhenSomeoneLeaves() async {
        fake.put(MealSlot(place(0, .dinner), leftOut: [mihai]), UUID())
        await model.load()
        XCTAssertEqual(model.slot(replacing: model.meals[0]).leftOut, [mihai])
        model.membersLeft()
        XCTAssertEqual(model.slot(replacing: model.meals[0]).leftOut, [])
        model.planAgain(model.meals)
        await model.wait()
        XCTAssertEqual(fake.requests.last?.leftOut, [])
    }

    func testUndoCountsEveryoneWhenSomeoneHasLeftSince() async {
        fake.put(MealSlot(place(0, .dinner), leftOut: [mihai]), UUID())
        await model.load()
        let before = model.meals
        _ = await model.remove(before)
        model.membersLeft()
        await model.load()
        _ = await model.putBack(before)
        XCTAssertEqual(fake.choices.last?.map(\.slot.leftOut), [[]])
    }

    func testAMealThatCouldntBeRemovedCountsEveryoneToo() async {
        fake.put(MealSlot(place(0, .dinner), leftOut: [mihai]), UUID())
        await model.load()
        fake.saveError = URLError(.timedOut)
        _ = await model.remove(model.meals)
        XCTAssertEqual(model.meals.map(\.leftOut), [[mihai]])
        fake.whileWaiting = { [model] in await model.membersLeft() }
        _ = await model.remove(model.meals)
        XCTAssertEqual(model.meals.map(\.leftOut), [[]])
    }

    /// The question to remove them, or Try again, still has the meals from before someone left.
    func testRemovingTheSameMealsAgainDoesntForgetThatSomeoneLeft() async {
        fake.put(MealSlot(place(0, .dinner), leftOut: [mihai]), UUID())
        await model.load()
        let before = model.meals
        fake.saveError = URLError(.timedOut)
        _ = await model.remove(before)
        model.membersLeft()
        fake.saveError = nil
        _ = await model.remove(before)
        _ = await model.putBack(before)
        XCTAssertEqual(fake.choices.last?.map(\.slot.leftOut), [[]])
    }

    func testABlockedMealIsPlannedForEveryoneWhenSomeoneHasLeft() async {
        let cake = BlockedMeal(place: place(0, .lunch), dishes: [BlockedMeal.Dish(title: "Cake", checks: [FakeRecipeService.nuts(ana)], eaters: [ana])])
        fake.answers = [.success(PlanResult(blocked: [cake]))]
        model.plan([MealSlot(place(0, .lunch), leftOut: [mihai])])
        await model.wait()
        XCTAssertEqual(model.blocked.map(\.away), [[mihai]])
        model.membersLeft()
        XCTAssertEqual(model.blocked.map(\.away), [[]])
        // The same when they leave while it is planned.
        fake.answers = [.success(PlanResult(blocked: [cake]))]
        fake.whileWaiting = { [model] in await model.membersLeft() }
        model.plan([MealSlot(place(0, .lunch), leftOut: [mihai])])
        await model.wait()
        XCTAssertEqual(model.blocked.map(\.away), [[]])
    }

    /// Other people are another request: the server refuses them under the same id.
    func testTryAgainCountsEveryoneWhenSomeoneHasLeft() async {
        let slot = MealSlot(place(0, .dinner), leftOut: [mihai])
        for leavesMeanwhile in [false, true] {
            let first = fake.calls.count
            fake.answers = [.failure(AIFailure.interrupted)]
            if leavesMeanwhile { fake.whileWaiting = { [model] in await model.membersLeft() } }
            model.plan([slot], foods: ["Spanac"])
            await model.wait()
            fake.whileWaiting = nil
            if !leavesMeanwhile { model.membersLeft() }
            XCTAssertEqual(model.job?.status, .failed(.interrupted))
            await until { self.fake.stopped.last == self.fake.calls[first] }
            fake.answers = [.success(PlanResult(planned: [slot.place]))]
            model.retry()
            await model.wait()
            XCTAssertNil(model.job)
            XCTAssertEqual(fake.requests[first].leftOut, [mihai])
            XCTAssertEqual(fake.requests[first + 1].leftOut, [])
            XCTAssertEqual(fake.requests[first].wish, fake.requests[first + 1].wish)
            XCTAssertNotEqual(fake.calls[first], fake.calls[first + 1])
        }
    }

    func testTheNextRequestCountsEveryoneWhenSomeoneLeavesDuringTheFirst() async {
        fake.whileWaiting = { [model] in await model.membersLeft() }
        model.plan([MealSlot(place(0, .lunch)), MealSlot(place(0, .dinner), leftOut: [mihai])])
        await model.wait()
        XCTAssertEqual(fake.requests.map(\.leftOut), [[], []])
    }

    /// Without allergies there is no check that names them.
    func testAMealForSomeoneNewReadsTheHousehold() async {
        let joined = UUID()
        var home: Set = [ana, mihai], reads = 0
        model.members = { home }
        model.reloadMembers = { [ana, mihai] in (home, reads) = ([ana, mihai, joined], reads + 1) }
        fake.saved = [PlannedMeal(id: UUID(), place: place(0, .dinner), variantID: UUID(), servings: 2, leftOut: [mihai], eaters: [ana, joined])]
        await model.load()
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(model.eaters(of: model.meals[0]), [ana, joined])
        await model.load()
        XCTAssertEqual(reads, 1, "Only when there is someone new")
        // The same for one that isn't in the plan.
        home = [ana, mihai]
        fake.saved = []
        fake.answers = [.success(PlanResult(blocked: [
            BlockedMeal(place: place(0, .lunch), dishes: [BlockedMeal.Dish(title: "Tort", checks: [FakeRecipeService.nuts(mihai)], eaters: [ana, mihai, joined])]),
        ]))]
        model.plan([MealSlot(place(0, .lunch))])
        await model.wait()
        XCTAssertEqual(reads, 2)
    }

    // MARK: Adding a recipe by hand

    func testARecipePickedByHandReadsTheHouseholdFirst() async {
        var question: String?, eating = 1
        let choice = { [mihai] in
            MealChoice(slot: MealSlot(self.place(0, .dinner), leftOut: [mihai]), variantID: UUID(), servings: eating)
        }
        // Someone joined, and can't have it.
        model.reloadChecks = { (question, eating) = ("It breaks an allergy. Dan: nuts", 2) }
        var saved = await model.set(at: place(0, .dinner), seen: nil, question: { question }, choice: choice)
        XCTAssertEqual(saved, .asks)
        XCTAssertTrue(fake.choices.isEmpty, "Nothing is planned without asking")
        saved = await model.set(at: place(0, .dinner), seen: question, question: { question }, choice: choice)
        XCTAssertEqual(saved, .all, "Plan it anyway")
        XCTAssertEqual(model.meals.map(\.leftOut), [[mihai]])
    }

    func testWhoJustJoinedGetsAServing() async {
        var eating = 1
        model.reloadChecks = { eating = 2 }
        _ = await model.set(at: place(0, .dinner), seen: nil, question: { nil }, choice: {
            MealChoice(slot: MealSlot(self.place(0, .dinner)), variantID: UUID(), servings: eating)
        })
        XCTAssertEqual(fake.choices.last?.map(\.shared.servings), [2])
    }

    func testNothingIsPlannedByHandWhenTheHouseholdCantBeRead() async {
        model.reloadChecks = { throw URLError(.notConnectedToInternet) }
        let saved = await model.set(at: place(0, .dinner), seen: nil, question: { nil }, choice: {
            MealChoice(slot: MealSlot(self.place(0, .dinner)), variantID: UUID(), servings: 1)
        })
        XCTAssertEqual(saved, .failed)
        XCTAssertTrue(fake.choices.isEmpty)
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
            PickRecipeSheet.Option.all(of: [pie, soup], eatenBy: eaters, in: home).map { $0.check.planQuestion != nil }
        }
        XCTAssertEqual(warned(nil), [false, true], "Favourites first")
        XCTAssertEqual(warned([ana, mihai]), [false, true])
        XCTAssertEqual(warned([ana]), [false, false])
    }

    func testThePlansRowsWarnForThoseWhoEatTheMeal() {
        let pie = withNuts()
        model.members = { [ana, mihai] in [ana, mihai] }
        func notices(_ leftOut: Set<UUID>, _ variant: RecipeVariant?) -> Int {
            let meal = PlannedMeal(id: UUID(), place: place(0, .dinner), variantID: variant?.id, servings: 2, leftOut: leftOut)
            return model.check(PlannedDish(
                meal: meal, recipe: pie, variant: variant, content: nil, stock: nil, expiring: [], mayGoOff: []), in: home).notices.count
        }
        XCTAssertEqual(notices([], pie.variants[0]), 1)
        XCTAssertEqual(notices([ana], pie.variants[0]), 1)
        XCTAssertEqual(notices([mihai], pie.variants[0]), 0)
        XCTAssertEqual(notices([], nil), 0, "Its recipe was deleted")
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
        model.plan([MealSlot(place(0, .lunch)), MealSlot(place(0, .dinner), leftOut: [UUID()])])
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

    func testCookingFromRecipesIsAboutToday() async throws {
        let variant = UUID()
        fake.put(MealSlot(place(0, .dinner)), variant)
        fake.put(MealSlot(place(1, .dinner)), variant)
        await model.load()
        func today(_ variant: UUID) -> PlannedMeal? { CookedTarget.recipe(on: place(0, .dinner).day).find(variant, in: model.meals) }
        XCTAssertNil(today(UUID()))
        try await model.setCooked(true, XCTUnwrap(today(variant)).id)
        XCTAssertEqual(model.meals.map(\.isCooked), [true, false])
        XCTAssertTrue(fake.saved[0].isCooked)
        XCTAssertNil(today(variant), "Tomorrow's is another meal")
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
        model.plan([MealSlot(place(0, .lunch)), MealSlot(place(0, .dinner), leftOut: [UUID()])])
        await until { self.fake.calls.count == 2 }
        model.stop()
        XCTAssertEqual(model.meals.map(\.place), [place(0, .lunch)])
        XCTAssertNil(model.job)
        await until { self.fake.stopped == [self.fake.calls[1]] }
    }

    // MARK: Long plans

    /// 14 dinners' worth: four days, and then three.
    private var week: [MealSlot] { (1...7).flatMap { day in [Meal.lunch, .dinner].map { MealSlot(place(day, $0)) } } }

    private let nothing = PlanStock([], recipes: [], pantry: nil)

    func testALongPlanIsAskedForInPartsAndShowsAsItComes() async {
        let second = expectation(description: "the second part is asked for"), calls = Counter(), gate = Gate()
        fake.whileWaiting = {
            guard calls.next() == 2 else { return }
            second.fulfill()
            await gate.wait()
        }
        model.plan(week, foods: ["Spanac"])
        XCTAssertEqual(model.job?.places.count, 14)
        await fulfillment(of: [second], timeout: 5)
        XCTAssertEqual(model.meals.map(\.place), week.prefix(8).map(\.place), "The first days are there")
        XCTAssertEqual(model.job?.places, Set(week.suffix(6).map(\.place)), "Only the others are still being planned")
        XCTAssertTrue(outcomes.isEmpty)
        gate.open()
        await model.wait()
        XCTAssertEqual(fake.requests.map(\.slots), [Array(week.prefix(8)), Array(week.suffix(6))])
        XCTAssertEqual(Set(fake.calls.map(\.id)).count, 2)
        XCTAssertEqual(model.meals.map(\.place), week.map(\.place))
        XCTAssertNil(model.job)
        XCTAssertEqual(outcomes, [PlanOutcome(result: PlanResult(planned: week.map(\.place)))], "It is said once")
        // Food to use soon goes into the first days, and isn't planned twice.
        XCTAssertEqual(fake.requests[0].wish?.contains("Spanac"), true)
        XCTAssertNil(fake.requests[1].wish)
    }

    func testAPartThatFailsKeepsTheOthersAndOnlyTheRestIsTriedAgain() async {
        fake.whileWaiting = { [fake] in if fake.calls.count == 2 { throw AIFailure.unusableAnswer } }
        model.plan(week)
        await model.wait()
        XCTAssertEqual(model.job?.status, .failed(.unusableAnswer))
        XCTAssertEqual(model.job?.hasPlanned, true)
        XCTAssertEqual(model.job?.slots, Array(week.suffix(6)))
        XCTAssertEqual(outcomes.last, PlanOutcome(result: PlanResult(planned: week.prefix(8).map(\.place)), failure: .unusableAnswer))
        let before = model.meals
        XCTAssertEqual(before.map(\.place), week.prefix(8).map(\.place))
        model.retry()
        await model.wait()
        XCTAssertEqual(fake.requests.count, 3)
        XCTAssertEqual(fake.requests[2], fake.requests[1])
        XCTAssertEqual(fake.calls[2], fake.calls[1])
        XCTAssertEqual(Array(model.meals.prefix(8)), before, "Nothing is planned again")
        XCTAssertEqual(model.meals.count, 14)
    }

    func testNothingMoreIsAskedForAfterAFailure() async {
        let long = (1...7).flatMap { day in Meal.planned.map { MealSlot(place(day, $0)) } }
        fake.answers = [.failure(AIFailure.unavailable)]
        model.plan(long)
        await model.wait()
        XCTAssertEqual(fake.requests.count, 1)
        XCTAssertEqual(model.job?.slots.count, 21)
        XCTAssertEqual(model.job?.hasPlanned, false)
        XCTAssertEqual(model.job?.mayHaveSaved, false, "So the card can say that nothing changed")
    }

    /// Between two parts, when no request is running.
    func testStoppingWhileThePlanIsReadShowsWhatIsDone() async {
        let reading = expectation(description: "the plan is read")
        fake.whileLoading = {
            reading.fulfill()
            try? await Task.sleep(for: .seconds(5))
        }
        model.plan(week, foods: ["Spanac"])
        model.foods = ["Spanac"]
        await fulfillment(of: [reading], timeout: 5)
        model.stop()
        XCTAssertNil(model.job)
        await until { !self.model.meals.isEmpty }
        XCTAssertEqual(model.meals.map(\.place), week.prefix(8).map(\.place))
        XCTAssertEqual(fake.requests.count, 1, "The rest isn't asked for")
        XCTAssertEqual(model.foods, [], "It was sent")
        XCTAssertTrue(outcomes.isEmpty)
    }

    /// A meal that is empty because of an allergy must say so.
    func testStoppingWhileThePlanIsReadKeepsWhyMealsArentPlanned() async {
        let reading = expectation(description: "the household is read")
        model.members = { [UUID()] }
        model.reloadMembers = {
            reading.fulfill()
            try? await Task.sleep(for: .seconds(5))
        }
        fake.answers = [.success(PlanResult(blocked: [cake(place(1, .lunch))], failed: [place(2, .dinner)]))]
        model.plan(week)
        await fulfillment(of: [reading], timeout: 5)
        model.stop()
        XCTAssertEqual(model.blocked.map(\.place), [place(1, .lunch)])
        XCTAssertEqual(model.unplanned.map(\.slots.count), [1])
    }

    private func cake(_ place: MealPlace) -> BlockedMeal {
        BlockedMeal(place: place, dishes: [BlockedMeal.Dish(title: "Tort", checks: [FakeRecipeService.nuts(mihai)], eaters: [mihai])])
    }

    /// The first part leaves out a meal, and the second one breaks off. The server may still be working on that one.
    private func planWeekWithoutItsEnd(_ failure: AIFailure = .interrupted) async {
        fake.saved = []
        await model.load()
        fake.answers = [.success(PlanResult(planned: week.prefix(7).map(\.place), failed: [week[7].place])), .failure(failure)]
        model.plan(week)
        await model.wait()
    }

    func testTheDaysThatWaitStayWhileAnotherMealIsPlanned() async {
        await planWeekWithoutItsEnd()
        let rest = Array(week.suffix(6))
        fake.whileWaiting = { @MainActor [model, week] in
            XCTAssertEqual(model.job?.slots, [week[7]], "Only this one shows as being planned")
        }
        model.planAgain(model.unplanned[0], nothing)
        await model.wait()
        fake.whileWaiting = nil
        XCTAssertEqual(model.job?.status, .failed(.interrupted))
        XCTAssertEqual(model.job?.slots, rest)
        XCTAssertEqual(model.job?.hasPlanned, true)
        XCTAssertEqual(model.message(for: outcomes.last!, isShown: false)?.text, String(localized: "Not all meals are planned"))
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(fake.stopped, [], "What the server may still be doing goes on")
        model.retry()
        await model.wait()
        XCTAssertNil(model.job)
        XCTAssertEqual(fake.requests.map(\.slots.count), [8, 6, 1, 6])
        XCTAssertEqual(fake.calls[3], fake.calls[1], "So its answer isn't lost, nor paid for twice")
    }

    func testAMealPlannedMeanwhileDoesntWaitAnyMore() async {
        for failure in [AIFailure.interrupted, .unavailable] {
            let first = fake.calls.count, stopped = fake.stopped.count
            await planWeekWithoutItsEnd(failure)
            model.plan([week[9]])
            await model.wait()
            XCTAssertEqual(model.job?.slots, [week[8]] + week.suffix(4))
            model.retry()
            await model.wait()
            XCTAssertNotEqual(fake.calls[first + 3], fake.calls[first + 1], "Another request")
            XCTAssertEqual(fake.stopped.dropFirst(stopped), failure == .interrupted ? [fake.calls[first + 1]] : [])
        }
        await planWeekWithoutItsEnd()
        model.plan(Array(week.suffix(6)))
        await model.wait()
        XCTAssertNil(model.job, "Nothing is left")
    }

    func testWhatWaitsComesAfterAnotherMealThatFails() async {
        await planWeekWithoutItsEnd()
        fake.answers = [.failure(AIFailure.refused)]
        model.planAgain(model.unplanned[0], nothing)
        await model.wait()
        XCTAssertEqual(model.job?.status, .failed(.refused))
        XCTAssertEqual(model.job?.slots, [week[7]] + week.suffix(6))
        XCTAssertEqual(model.job?.isRefused, true)
        XCTAssertEqual(model.job?.hasPlanned, true, "The first days are there, whatever became of this meal")
        XCTAssertEqual(model.job?.canGoOn, true)
        model.retry()
        await model.wait()
        XCTAssertNil(model.job)
        XCTAssertEqual(fake.requests.map(\.slots.count), [8, 6, 1, 6], "What was refused isn't asked for again")
        fake.answers = [.failure(AIFailure.refused)]
        model.plan([week[0]])
        await model.wait()
        XCTAssertEqual(model.job?.canGoOn, false)
        model.retry()
        XCTAssertEqual(model.isPlanning, false)
    }

    func testStoppingAnotherMealKeepsWhatWaits() async {
        await planWeekWithoutItsEnd()
        let asked = expectation(description: "the other meal is asked for")
        fake.whileWaiting = {
            asked.fulfill()
            try await Task.sleep(for: .seconds(5))
        }
        model.plan([week[7]])
        await fulfillment(of: [asked], timeout: 5)
        model.stop()
        XCTAssertEqual(model.job?.status, .failed(.interrupted))
        XCTAssertEqual(model.job?.slots, Array(week.suffix(6)))
        await until { !self.fake.stopped.isEmpty }
        XCTAssertEqual(fake.stopped, [fake.calls[2]])
        model.stop()
        XCTAssertNil(model.job, "Dismissed")
        await until { self.fake.stopped.count == 2 }
        XCTAssertEqual(fake.stopped.last, fake.calls[1])
    }

    func testWhatWaitsCountsEveryoneWhenSomeoneLeavesMeanwhile() async {
        fake.answers = [.failure(AIFailure.interrupted)]
        model.plan(week.suffix(2).map { MealSlot($0.place, leftOut: [mihai]) })
        await model.wait()
        fake.whileWaiting = { [model] in await model.membersLeft() }
        model.plan([week[0]])
        await model.wait()
        fake.whileWaiting = nil
        XCTAssertEqual(model.job?.slots.map(\.leftOut), [[], []])
        await until { !self.fake.stopped.isEmpty }
        XCTAssertEqual(fake.stopped, [fake.calls[0]])
    }

    /// The server no longer sees the first ones in the plan when it plans the last days.
    func testEachPartNamesTheDishesThatAllOfThemReplace() async {
        for slot in week { fake.put(slot, UUID()) }
        await model.load()
        let old = model.meals.compactMap(\.variantID)
        fake.answers = [.success(PlanResult()), .failure(AIFailure.unavailable)]
        model.planAgain(model.meals)
        await model.wait()
        XCTAssertEqual(fake.requests.map(\.replaced), [old, old])
        model.planAgain([model.meals[9]])
        await model.wait()
        XCTAssertEqual(fake.requests[2].replaced, [], "It is in the plan still")
        model.retry()
        await model.wait()
        XCTAssertEqual(fake.requests[3].slots.count, 5)
        XCTAssertEqual(fake.requests[3].replaced, old)
    }

    func testNoMoreReplacedDishesThanTheServerTakes() {
        let ids = (0..<150).map { _ in UUID() }
        let job = PlanJob(slots: week, for: [], preferFavourites: false, foods: [], replaced: [ids[0]] + ids)
        XCTAssertEqual(job.asks.map(\.request.replaced), [Array(ids.prefix(100)), Array(ids.prefix(100))])
    }

    /// The days the AI won't plan stay empty, and "Plan the rest" mustn't make them look planned.
    func testRefusedDaysKeepACardOnceTheRestIsPlanned() async {
        fake.answers = [.failure(AIFailure.refused)]
        model.plan(week)
        await model.wait()
        XCTAssertEqual(model.job?.isRefused, true)
        model.retry()
        await model.wait()
        XCTAssertNil(model.job)
        XCTAssertEqual(model.unplanned.map(\.reason), [.refused])
        XCTAssertEqual(model.unplanned.map(\.slots), [Array(week.prefix(8))])
        XCTAssertEqual(model.message(for: outcomes.last!, isShown: false)?.text, String(localized: "Not all meals are planned"))
        model.plan(Array(week.prefix(8)))
        await model.wait()
        XCTAssertEqual(model.unplanned, [], "Planned after all")
    }

    /// The server saved them, and the connection dropped before its answer.
    func testAPartThatWasSavedAfterAllDoesntCountAsFailed() async {
        fake.answers = [.failure(AIFailure.interrupted)]
        fake.whileWaiting = { @MainActor [fake, week] in for slot in week { fake.put(slot, UUID()) } }
        model.plan(week)
        await model.wait()
        fake.whileWaiting = nil
        XCTAssertNil(model.job)
        XCTAssertEqual(model.meals.count, week.count)
        XCTAssertNil(outcomes.last?.failure)
        XCTAssertEqual(model.message(for: outcomes.last!, isShown: false)?.text, String(localized: "Your plan is ready"))
    }

    /// The first days are there, only their answer isn't: "Couldn't plan your meals" would be wrong.
    func testDaysThatWereSavedAfterAllAreNamedAsPlanned() async {
        fake.answers = [.failure(AIFailure.interrupted)]
        fake.whileWaiting = { @MainActor [fake, week] in for slot in week.prefix(8) { fake.put(slot, UUID()) } }
        model.plan(week)
        await model.wait()
        fake.whileWaiting = nil
        XCTAssertEqual(model.job?.slots, Array(week.dropFirst(8)))
        XCTAssertEqual(model.job?.hasPlanned, true)
        XCTAssertNotNil(outcomes.last?.failure)
        XCTAssertEqual(model.message(for: outcomes.last!, isShown: false)?.text, String(localized: "Not all meals are planned"))
    }

    func testDaysThatSomeoneElsePlannedNeedNoCard() async {
        fake.answers = [.failure(AIFailure.refused)]
        model.plan(week)
        await model.wait()
        model.retry()
        await model.wait()
        fake.put(week[0], UUID())
        await model.load()
        XCTAssertEqual(model.unplanned.map(\.slots), [Array(week[1..<8])])
        for slot in week[1..<8] { fake.put(slot, UUID()) }
        await model.load()
        XCTAssertEqual(model.unplanned, [])
    }

    /// Those that still hold what was to be replaced aren't planned.
    func testACardStaysAsLongAsTheOldDishesAreThere() async {
        for slot in week.prefix(2) { fake.put(slot, UUID()) }
        await model.load()
        fake.answers = [.success(PlanResult(failed: week.prefix(2).map(\.place)))]
        model.planAgain(model.meals)
        await model.wait()
        await model.load()
        XCTAssertEqual(model.unplanned.map(\.slots.count), [2])
    }

    func testAMealWithOneOfItsDishesRemovedStillWaits() async {
        let stays = UUID(), slot = MealSlot(week[0].place, replaces: [stays, UUID()])
        fake.saved = [PlannedMeal(id: stays, place: slot.place, variantID: UUID(), servings: nil)]
        await model.load()
        fake.answers = [.failure(AIFailure.interrupted)]
        model.plan([slot])
        await model.wait()
        XCTAssertEqual(model.job?.slots, [slot])
    }

    func testOnlyMealsThatHoldOtherDishesDontWaitAnyMore() async {
        for slot in week { fake.put(slot, UUID()) }
        await model.load()
        fake.answers = [.failure(AIFailure.interrupted)]
        model.planAgain(model.meals)
        await model.wait()
        XCTAssertEqual(model.job?.slots.count, week.count, "They still hold what they are to replace")
        let call = fake.calls[0]
        fake.put(week[0], UUID())
        await model.load()
        XCTAssertEqual(model.job?.slots.map(\.place), week.dropFirst().map(\.place))
        model.retry()
        await model.wait()
        XCTAssertEqual(fake.calls[1], call, "Asked again as it was, so that a lost answer comes back")
        XCTAssertNil(model.job)
    }

    func testChangesOfOthersDontHideWhatIsntPlanned() async {
        func text() -> String? { model.message(for: outcomes.last!, isShown: false)?.text }
        fake.answers = [.success(PlanResult(kept: [week[1].place], blocked: [cake(week[0].place)]))]
        model.plan(Array(week.prefix(2)))
        await model.wait()
        let stays = outcomes.last!.result.staysText!
        XCTAssertEqual(text(), "\(String(localized: "Not all meals are planned: allergy warning")). \(stays)")
        // By hand it is only about that meal.
        let saved = await model.set([MealChoice(slot: MealSlot(week[5].place, replaces: [UUID()]), variantID: UUID(), servings: nil)])
        XCTAssertEqual(saved, .notAll)
        XCTAssertEqual(text(), outcomes.last!.result.staysText)
    }

    func testTheMessageSaysAllThatHappened() async {
        func text(_ isShown: Bool = false) -> String? { model.message(for: outcomes.last!, isShown: isShown)?.text }
        let notAll = String(localized: "Not all meals are planned")
        model.plan([week[0]])
        await model.wait()
        XCTAssertEqual(text(), String(localized: "Your plan is ready"))
        XCTAssertNil(text(true))
        // Someone changed two of the first part, and the second one fails.
        fake.answers = [.success(PlanResult(planned: week.prefix(6).map(\.place), kept: week[6...7].map(\.place))), .failure(AIFailure.unavailable)]
        model.plan(week)
        await model.wait()
        let stays = outcomes.last!.result.staysText!
        XCTAssertEqual(text(), "\(notAll). \(stays)")
        XCTAssertEqual(text(true), stays)
        // Failing again says nothing else, as the first days are there.
        fake.answers = [.failure(AIFailure.unavailable)]
        model.retry()
        await model.wait()
        XCTAssertEqual(text(), notAll)
        // What was blocked before the failure still is.
        fake.answers = [.success(PlanResult(blocked: [cake(week[0].place)])), .failure(AIFailure.unavailable)]
        model.plan(week)
        await model.wait()
        model.retry()
        await model.wait()
        XCTAssertNil(model.job)
        XCTAssertEqual(text(), String(localized: "Not all meals are planned: allergy warning"))
        model.dismissBlocked(week[0].place)
        fake.answers = [.failure(AIFailure.unavailable)]
        model.plan([MealSlot(place(9, .dinner))])
        await model.wait()
        XCTAssertEqual(text(), String(localized: "Couldn't plan your meals"))
    }

    func testAnotherPlanRightAfterStoppingIsLeftAlone() async {
        let reading = expectation(description: "the plan is read"), gate = Gate(), other = MealSlot(place(7, .snack))
        fake.whileLoading = {
            reading.fulfill()
            await gate.wait()
        }
        model.plan(week)
        await fulfillment(of: [reading], timeout: 5)
        model.stop()
        let second = expectation(description: "the other plan is asked for"), answer = Gate()
        fake.whileWaiting = {
            second.fulfill()
            await answer.wait()
        }
        model.plan([other])
        await fulfillment(of: [second], timeout: 5)
        gate.open()
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.job?.slots, [other])
        XCTAssertEqual(model.isPlanning, true)
        answer.open()
        await model.wait()
        XCTAssertEqual(fake.requests.map(\.slots.count), [8, 1])
        XCTAssertEqual(outcomes, [PlanOutcome(result: PlanResult(planned: [other.place]))])
    }

    func testNothingIsReadOrAskedForAfterSigningOutBetweenParts() async {
        let reading = expectation(description: "the plan is read")
        fake.whileLoading = {
            reading.fulfill()
            try? await Task.sleep(for: .seconds(5))
        }
        model.plan(week)
        await fulfillment(of: [reading], timeout: 5)
        let task = Task { await model.wait() }
        model.reset()
        await task.value
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(fake.reads, 1)
        XCTAssertEqual(fake.requests.count, 1)
        XCTAssertTrue(model.meals.isEmpty)
        XCTAssertNil(model.job)
    }

    func testWhatAPartCouldntPlanShowsBeforeTheOthersAreDone() async {
        let second = expectation(description: "the second part is asked for"), calls = Counter()
        let blocked = BlockedMeal(place: place(1, .lunch), dishes: [BlockedMeal.Dish(title: "Tort", checks: [FakeRecipeService.nuts(mihai)], eaters: [mihai])])
        fake.answers = [.success(PlanResult(blocked: [blocked], failed: [place(2, .dinner)]))]
        fake.whileWaiting = {
            guard calls.next() == 2 else { return }
            second.fulfill()
            try await Task.sleep(for: .seconds(5))
        }
        model.plan(week, foods: ["Spanac"])
        await fulfillment(of: [second], timeout: 5)
        XCTAssertEqual(model.blocked.map(\.place), [place(1, .lunch)])
        XCTAssertEqual(model.unplanned, [UnplannedMeals(reason: .failed, slots: [MealSlot(place(2, .dinner))], foods: ["Spanac"])])
        model.stop()
        XCTAssertEqual(model.unplanned.count, 1, "They stay when the rest is stopped")
    }

    /// Food from Use soon is still to be used when the AI left out its meal.
    func testAMealThatWasLeftOutIsAskedForAgainWithItsFood() async {
        fake.answers = [.success(PlanResult(failed: [place(1, .dinner)])), .success(PlanResult(failed: [place(6, .dinner)]))]
        model.foods = ["Spanac", "Unt"]
        model.plan(week, foods: ["Spanac", "Unt"])
        await model.wait()
        XCTAssertEqual(model.foods, [], "Sent, so the next plan doesn't ask for them again")
        XCTAssertEqual(model.unplanned.map(\.slots.count), [2])
        model.planAgain(model.unplanned[0], nothing)
        await model.wait()
        XCTAssertEqual(fake.requests[2].slots.map(\.place), [place(1, .dinner), place(6, .dinner)])
        XCTAssertEqual(fake.requests[2].wish, fake.requests[0].wish)
        XCTAssertNotNil(fake.requests[2].wish)
        XCTAssertNotEqual(fake.calls[2], fake.calls[0])
        // Not what another dish uses by now. The one that is to be planned again doesn't count.
        for (day, sent) in [(3, false), (1, true)] {
            fake.saved = []
            await model.load()
            fake.answers = [.success(PlanResult(failed: [place(1, .dinner)]))]
            model.plan([MealSlot(place(1, .dinner))], foods: ["Spanac"])
            await model.wait()
            model.planAgain(model.unplanned[0], PlanStockTests.pie(on: place(day, .dinner)))
            await model.wait()
            XCTAssertEqual(fake.requests.last?.wish?.contains("Spanac"), sent ? true : nil)
        }
        // One that had none gets none.
        fake.saved = []
        await model.load()
        fake.answers = [.success(PlanResult(failed: [place(1, .dinner)]))]
        model.plan([MealSlot(place(1, .dinner))])
        await model.wait()
        model.planAgain(model.unplanned[0], nothing)
        await model.wait()
        XCTAssertNil(fake.requests.last?.wish)
    }

    func testTheDaysOfPeopleWhoEatApartComeInOrder() async {
        let away = UUID()
        model.plan(week + week.map { MealSlot(MealPlace(day: $0.place.day, meal: .breakfast), leftOut: [away]) }.prefix(1))
        await model.wait()
        XCTAssertEqual(fake.requests.map { $0.slots[0].place.day }, [1, 1, 5].map { today.adding(days: $0) })
        XCTAssertEqual(fake.requests.map(\.leftOut), [[], [away], []])
    }

    func testWhoLeavesDuringALongPlanCountsInTheRest() async {
        let calls = Counter()
        fake.whileWaiting = { [model] in if calls.next() == 1 { await model.membersLeft() } }
        fake.answers = [.success(PlanResult(failed: [place(1, .lunch)]))]
        model.plan(week.map { MealSlot($0.place, leftOut: [mihai]) })
        await model.wait()
        XCTAssertEqual(fake.requests.map(\.leftOut), [[mihai], []])
        XCTAssertEqual(model.unplanned[0].slots[0].leftOut, [])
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
            isCooked: cooked)
    }

    /// A plan with one dish, which uses the spinach of the pantry.
    static func pie(on place: MealPlace) -> PlanStock {
        let tests = PlanStockTests(), pie = tests.recipe("Pie", [("spanac", 300)])
        let spinach = PantryItem(id: UUID(), name: "Spanac", amount: .quantity(500, .g), expiresOn: Day().adding(days: 9), isEstimated: false)
        return PlanStock([PlannedMeal(id: UUID(), place: place, variantID: pie.variants[0].id, servings: 2)], recipes: [pie], pantry: [spinach])
    }

    func testFoodThatADishUsesIsntAskedForAgain() {
        let pie = recipe("Pie", [("spanac", 300)]), foods = ["Unt", "Spanac"]
        let pantry = [food("Spanac", .quantity(500, .g), 30), food("Unt", .quantity(200, .g), 6)]
        let stock = PlanStock([meal(pie, 1)], recipes: [pie], pantry: pantry, now: now)
        XCTAssertEqual(stock.unused(foods, besides: []), ["Unt"])
        XCTAssertEqual(stock.unused(foods, besides: [stock.dishes[0].meal.place]), foods)
        XCTAssertEqual(PlanStock([meal(pie, 1)], recipes: [pie], pantry: nil, now: now).unused(foods, besides: []), foods, "Nobody knows")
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
