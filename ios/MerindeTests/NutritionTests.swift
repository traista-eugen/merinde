import XCTest
@testable import Merinde

/// What a serving has, asking the AI for it, and what someone eats on a day.
@MainActor
final class NutritionTests: XCTestCase {
    private let fake = FakeRecipeService()
    private lazy var model = RecipesModel(service: fake)
    private let pie = nutritious("Pie", open), soup = nutritious("Soup", open)
    private var variant: RecipeVariant { model.recipe(pie.id)!.original! }
    private var place: NutritionRequest.Place { .recipe(pie.variants[0].id) }
    private var ids: [RecipeVersion.ID] { model.openNutrition(of: [variant]) }

    private static let open = RecipeNutrition(
        isEstimated: true, canAsk: true, lines: [.init(missing: .notEstimated), .init(missing: .notEstimated)])
    private static func full(_ kcal: Double = 510, protein: Double = 20) -> RecipeNutrition {
        RecipeNutrition(
            perServing: .init(kcal: kcal, protein: protein, carbs: 30, fat: 10, saturated: 4), isEstimated: true,
            lines: [.init(source: .estimate, isEstimated: true, kcal: kcal), .init(source: .label, kcal: 0)])
    }
    /// The second ingredient, telemea, isn't counted.
    private static func partial(_ missing: RecipeNutrition.Missing = .noWeight, canAsk: Bool = true) -> RecipeNutrition {
        var one = full(300)
        (one.isIncomplete, one.canAsk, one.lines[1]) = (true, canAsk, .init(missing: missing))
        return one
    }
    private static func nutritious(_ title: String, _ nutrition: RecipeNutrition?) -> Recipe {
        var recipe = FakeRecipeService.recipe(title)
        recipe.variants[0].current.nutrition = nutrition
        return recipe
    }

    private func open(_ recipes: [Recipe]? = nil) async {
        fake.saved = recipes ?? [pie]
        await model.load()
    }

    private func answer(_ nutrition: RecipeNutrition, left: Int) -> Result<NutritionAnswer, Error> { answer([(pie, nutrition)], left: left) }

    private func answer(_ all: [(Recipe, RecipeNutrition)], left: Int) -> Result<NutritionAnswer, Error> {
        .success(NutritionAnswer(versions: Dictionary(uniqueKeysWithValues: all.map { ($0.0.variants[0].current.id, $0.1) }), left: left))
    }

    /// The first ingredient has its estimate, the second doesn't.
    private static let half = RecipeNutrition(
        isEstimated: true, canAsk: true, lines: [.init(source: .estimate, isEstimated: true, kcal: 5), .init(missing: .notEstimated)])

    /// Somebody else's edit, on the server.
    private func edit(_ index: Int, _ nutrition: RecipeNutrition) {
        fake.saved[index].variants[0].current = RecipeVersion(
            id: UUID(), number: 2, content: FakeRecipeService.content, createdBy: nil, createdAt: Date(), nutrition: nutrition)
    }

    // MARK: Asking

    func testOpeningARecipeAsksNobody() async {
        await open()
        model.recipeAppeared(pie.id)
        XCTAssertEqual(ids, [variant.current.id])
        XCTAssertNil(model.nutritionRequest(place, for: ids))
        await model.load()
        XCTAssertEqual(fake.nutritionAskedFor, [])
    }

    func testATapBringsTheNumbers() async {
        await open()
        fake.estimates = [answer(Self.full(), left: 0)]
        let asked = ids
        fake.whileWaiting = { [model, place] in
            await MainActor.run {
                guard model.recipes.first?.original?.current.nutrition?.canAsk == true else { return }
                XCTAssertEqual(model.nutritionRequest(place, for: asked)?.status, .running)
            }
        }
        let news = await model.workOutNutrition(place, for: asked)
        XCTAssertEqual(news, "Nutrition is worked out")
        XCTAssertEqual(fake.nutritionAskedFor, [asked])
        XCTAssertEqual(variant.current.nutrition, Self.full())
        XCTAssertEqual(ids, [], "Nothing is left to ask")
        await model.workOutNutrition(place, for: ids)
        XCTAssertEqual(fake.nutritionAskedFor.count, 1)
    }

    func testASecondTapDoesntAskAgain() async {
        await open([pie, soup])
        fake.estimates = [answer(Self.full(), left: 0)]
        let asked = ids, both = model.openNutrition(of: model.recipes.flatMap(\.variants))
        XCTAssertEqual(both.count, 2)
        fake.whileWaiting = { [model, place, fake] in
            fake.whileWaiting = nil
            // Also not from the plan, for the same recipe.
            await model.workOutNutrition(place, for: asked)
            await model.workOutNutrition(.plan, for: both)
            await MainActor.run { XCTAssertNotNil(model.nutritionRequest(.plan, for: both)) }
        }
        await model.workOutNutrition(place, for: asked)
        XCTAssertEqual(fake.nutritionAskedFor.count, 1)
    }

    func testTheRestIsAskedForWhileFewerAreLeft() async {
        await open()
        fake.estimates = [answer(Self.half, left: 1), answer(Self.full(), left: 0)]
        await model.workOutNutrition(place, for: ids)
        XCTAssertEqual(fake.nutritionAskedFor.count, 2)
        XCTAssertEqual(Set(fake.calls.map(\.id)).count, 2, "Another request")
        XCTAssertEqual(variant.current.nutrition, Self.full())
    }

    func testItStopsWhenNothingComes() async {
        await open()
        // Both foods were open before, and both still are.
        fake.estimates = [.success(NutritionAnswer(left: 2)), answer(Self.half, left: 1), .success(NutritionAnswer(left: 1))]
        let news = await model.workOutNutrition(place, for: ids)
        XCTAssertEqual(fake.nutritionAskedFor.count, 1)
        XCTAssertEqual(news, NutritionText.partly)
        XCTAssertEqual(model.nutritionRequest(place, for: ids)?.status, .partly)
        // A tap is a new request: the old one would give the same answer again.
        await model.workOutNutrition(place, for: ids)
        XCTAssertEqual(fake.nutritionAskedFor.count, 3)
        XCTAssertEqual(Set(fake.calls.map(\.id)).count, 3)
        XCTAssertEqual(model.nutritionRequest(place, for: ids)?.status, .partly)
    }

    /// With these foods, none of which is counted.
    private static func recipe(_ foods: [String: RecipeNutrition.Missing], like old: Recipe) -> Recipe {
        var recipe = old
        let names = foods.keys.sorted()
        recipe.variants[0].current = RecipeVersion(
            id: UUID(), number: 1,
            content: RecipeContent(
                servings: 2, totalMinutes: 9, ingredients: names.map { Ingredient(name: $0, quantity: 1, unit: nil, allergens: [], productID: nil) }, steps: []),
            createdBy: nil, createdAt: Date(),
            nutrition: RecipeNutrition(isEstimated: true, isIncomplete: true, canAsk: true, lines: names.map { .init(missing: foods[$0]) }))
        return recipe
    }

    /// Flour nobody has estimated, and two foods whose weight nobody is asked about any more: the server counts one, the
    /// phone three.
    func testTheServersNumberAloneIsNoProgress() async {
        let bread = Self.recipe(["Făină": .notEstimated, "Napi": .noWeight, "Telina": .noWeight], like: pie)
        await open([bread])
        fake.estimates = [.success(NutritionAnswer(left: 1))]
        let news = await model.workOutNutrition(place, for: ids)
        XCTAssertEqual(fake.nutritionAskedFor.count, 1, "The AI skipped the flour")
        XCTAssertEqual(news, NutritionText.partly)
    }

    /// The phone counts fewer foods, but the server doesn't.
    func testThePhonesNumberAloneIsNoProgress() async {
        let bread = Self.recipe(["A": .notEstimated, "B": .notEstimated, "C": .notEstimated], like: pie)
        await open([bread])
        func still(_ open: Int, left: Int) -> Result<NutritionAnswer, Error> {
            answer([(bread, RecipeNutrition(isEstimated: true, canAsk: true, lines: (0..<3).map {
                $0 < open ? .init(missing: .notEstimated) : .init(source: .estimate, isEstimated: true, kcal: 5)
            }))], left: left)
        }
        fake.estimates = [still(2, left: 1), still(1, left: 1)]
        let news = await model.workOutNutrition(place, for: ids)
        XCTAssertEqual(fake.nutritionAskedFor.count, 2)
        XCTAssertEqual(news, NutritionText.partly)
    }

    func testNothingIsAskedAboutWhatIsDone() async {
        await open()
        fake.estimates = [answer(Self.full(), left: 1)]
        let news = await model.workOutNutrition(place, for: ids)
        XCTAssertEqual(fake.nutritionAskedFor.count, 1)
        XCTAssertEqual(news, "Nutrition is worked out")
    }

    /// Foods that went with somebody's edit weren't estimated.
    func testAnEditIsNoProgress() async {
        let bread = Self.recipe(["Făină": .notEstimated], like: pie), beans = Self.recipe(["Fasole": .notEstimated], like: soup)
        await open([bread, beans])
        fake.whileWaiting = { [fake, self] in
            await MainActor.run { if fake.saved[0].variants[0].current.number == 1 { edit(0, Self.full()) } }
        }
        fake.estimates = [.success(NutritionAnswer(left: 1))]
        await model.workOutNutrition(.plan, for: model.openNutrition(of: model.recipes.flatMap(\.variants)))
        XCTAssertEqual(fake.nutritionAskedFor.count, 1, "The AI skipped the beans")
    }

    func testAnOldVersionIsntAskedAboutAgain() async {
        await open()
        let asked = ids
        // Edited while the AI works, and the new one has a food to ask about too.
        fake.whileWaiting = { [fake, self] in
            await MainActor.run { if fake.saved[0].variants[0].current.number == 1 { edit(0, Self.open) } }
        }
        fake.estimates = [.success(NutritionAnswer(left: 1))]
        let news = await model.workOutNutrition(place, for: asked)
        XCTAssertEqual(fake.nutritionAskedFor, [asked])
        XCTAssertNil(news)
        XCTAssertNil(model.nutritionRequest(place, for: ids))
    }

    func testTheRestIsOnlyAboutWhatIsStillOpen() async {
        let stew = Self.nutritious("Stew", Self.open)
        await open([pie, soup, stew])
        let all = model.openNutrition(of: model.recipes.flatMap(\.variants))
        XCTAssertEqual(all.count, 3)
        fake.whileWaiting = { [fake, self] in
            await MainActor.run { if fake.saved[0].variants[0].current.number == 1 { edit(0, Self.open) } }
        }
        fake.estimates = [answer([(soup, Self.half), (stew, Self.full())], left: 1), answer([(soup, Self.full())], left: 0)]
        await model.workOutNutrition(.plan, for: all)
        XCTAssertEqual(fake.nutritionAskedFor, [all, [soup.variants[0].current.id]], "Not the edited pie, and not the finished stew")
    }

    /// It failed in one place and runs in another: "Try again" would pay for the same foods a second time.
    func testAFailureDoesntHideWhatRunsElsewhere() async {
        for isRecipeFirst in [true, false] {
            fake.whileWaiting = nil
            fake.estimates = []
            model.reset()
            await open([pie, soup])
            let one = ids, both = model.openNutrition(of: model.recipes.flatMap(\.variants))
            let recipe = (place, one), plan = (NutritionRequest.Place.plan, both)
            let (first, second) = isRecipeFirst ? (recipe, plan) : (plan, recipe), before = fake.nutritionAskedFor.count
            fake.estimates = [.failure(URLError(.timedOut)), answer([(pie, Self.full()), (soup, Self.full())], left: 0)]
            await model.workOutNutrition(first.0, for: first.1)
            XCTAssertEqual(model.nutritionRequest(first.0, for: first.1)?.status, .failed(.interrupted))
            fake.whileWaiting = { [fake, model] in
                fake.whileWaiting = nil
                await MainActor.run { XCTAssertEqual(model.nutritionRequest(first.0, for: first.1)?.status, .running) }
                await model.workOutNutrition(first.0, for: first.1)
            }
            await model.workOutNutrition(second.0, for: second.1)
            XCTAssertEqual(fake.nutritionAskedFor.count, before + 2, "One failed and one paid, first in the recipe: \(isRecipeFirst)")
        }
    }

    func testTryAgainLeavesOutWhatWasEdited() async {
        await open([pie, soup])
        fake.estimates = [.failure(URLError(.badServerResponse)), answer([(soup, Self.full())], left: 0)]
        await model.workOutNutrition(.plan, for: model.openNutrition(of: model.recipes.flatMap(\.variants)))
        edit(0, Self.full())
        await model.load()
        let rest = model.openNutrition(of: model.recipes.flatMap(\.variants))
        XCTAssertNil(model.nutritionRequest(.plan, for: rest))
        await model.workOutNutrition(.plan, for: rest)
        XCTAssertEqual(fake.nutritionAskedFor.last, [soup.variants[0].current.id])
        XCTAssertEqual(Set(fake.calls.map(\.id)).count, 2, "Another body needs another id")
    }

    func testAMissingWeightCanBeAskedForAlone() async {
        await open([Self.nutritious("Pie", Self.partial())])
        let pie = model.recipes[0], place = NutritionRequest.Place.recipe(pie.variants[0].id)
        let ids = model.openNutrition(of: pie.variants)
        XCTAssertEqual(ids.count, 1)
        // Nobody knows it, and nobody can be asked any more.
        fake.estimates = [.success(NutritionAnswer(versions: [ids[0]: Self.partial(canAsk: false)], left: 0))]
        let news = await model.workOutNutrition(place, for: ids)
        XCTAssertEqual(news, "Nutrition is worked out, not counted: Brânză telemea", "What the card says")
        XCTAssertNil(model.nutritionRequest(place, for: ids))
    }

    func testAFailureSaysWhyAndTheSameCallIsTriedAgain() async {
        await open()
        fake.estimates = [.failure(URLError(.timedOut)), answer(Self.full(), left: 0)]
        let asked = ids
        let news = await model.workOutNutrition(place, for: asked)
        XCTAssertEqual(news, AIFailure.interrupted.explanationOfNutrition)
        XCTAssertEqual(model.nutritionRequest(place, for: asked)?.status, .failed(.interrupted))
        let first = fake.calls
        fake.saved[0].variants[0].current.nutrition = Self.full()
        await model.workOutNutrition(place, for: asked)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(fake.calls, first + first, "Paid for once")
        XCTAssertEqual(fake.nutritionAskedFor, [asked, asked], "And with the same versions")
        XCTAssertEqual(variant.current.nutrition, Self.full())
    }

    /// The same body is needed for the same call, although some of the plan's dishes have their numbers by now.
    func testTryAgainInThePlanIsAboutTheSameDishes() async {
        await open([pie, soup])
        let both = model.openNutrition(of: model.recipes.flatMap(\.variants))
        fake.estimates = [.failure(URLError(.timedOut)), .success(NutritionAnswer())]
        await model.workOutNutrition(.plan, for: both)
        let first = fake.calls
        fake.saved[0].variants[0].current.nutrition = Self.full()
        await model.load()
        let left = model.openNutrition(of: model.recipes.flatMap(\.variants))
        XCTAssertEqual(left, [soup.variants[0].current.id])
        XCTAssertEqual(model.nutritionRequest(.plan, for: left)?.status, .failed(.interrupted))
        XCTAssertNil(model.nutritionRequest(.recipe(soup.variants[0].id), for: left), "Only where it was tapped")
        await model.workOutNutrition(.plan, for: left)
        XCTAssertEqual(fake.nutritionAskedFor, [both, both])
        XCTAssertEqual(fake.calls, first + first)
    }

    func testALostAnswerIsFoundInTheList() async {
        await open()
        fake.estimates = [.failure(URLError(.timedOut))]
        fake.saved[0].variants[0].current.nutrition = Self.full()
        let news = await model.workOutNutrition(place, for: ids)
        XCTAssertEqual(news, "Nutrition is worked out")
        XCTAssertEqual(variant.current.nutrition, Self.full())
    }

    /// The list can't be read, but the answer is there.
    func testTheAnswerCountsWhenTheListDoesnt() async {
        await open()
        let asked = ids
        fake.estimates = [answer(Self.full(), left: 0)]
        fake.loadError = URLError(.notConnectedToInternet)
        await model.workOutNutrition(place, for: asked)
        XCTAssertEqual(variant.current.nutrition, Self.full())
        // One that doesn't fit the recipe is none.
        fake.loadError = nil
        await open()
        fake.loadError = URLError(.notConnectedToInternet)
        var other = Self.full()
        other.lines.removeLast()
        fake.estimates = [answer(other, left: 0)]
        await model.workOutNutrition(place, for: asked)
        XCTAssertEqual(variant.current.nutrition, Self.open)
    }

    func testStop() async {
        await open()
        let asked = ids
        fake.estimates = [.failure(APIError.refused(.stopped))]
        fake.whileWaiting = { [model, place] in
            await MainActor.run { model.nutritionRequest(place, for: asked).map { model.stopNutrition($0.call) } }
        }
        let news = await model.workOutNutrition(place, for: asked)
        XCTAssertNil(news)
        XCTAssertNil(model.nutritionRequest(place, for: asked))
        XCTAssertEqual(fake.stopped, fake.calls)
        // Done at the same moment: the numbers show, and the rest isn't asked for.
        fake.estimates = [answer(Self.partial(), left: 1)]
        await model.workOutNutrition(place, for: asked)
        XCTAssertEqual(fake.nutritionAskedFor.count, 2)
        XCTAssertEqual(variant.current.nutrition, Self.partial())
    }

    func testSomeoneChangesTheRecipeMeanwhile() async {
        await open()
        let asked = ids
        edit(0, Self.open)
        fake.estimates = [.success(NutritionAnswer(left: 0))]
        let news = await model.workOutNutrition(place, for: asked)
        XCTAssertNil(news)
        XCTAssertNotEqual(ids, asked)
        XCTAssertNil(model.nutritionRequest(place, for: ids), "The new one can be asked about")
    }

    func testAnAnswerAfterSigningOutIsDropped() async {
        await open()
        fake.estimates = [answer(Self.full(), left: 1)]
        fake.whileWaiting = { [model] in await model.reset() }
        let loads = fake.loads
        let news = await model.workOutNutrition(place, for: ids)
        XCTAssertNil(news)
        XCTAssertEqual(fake.loads, loads, "Nobody is signed in")
        XCTAssertEqual(model.recipes, [])
        XCTAssertEqual(fake.nutritionAskedFor.count, 1)
    }

    func testAsManyVersionsAsTheServerTakes() async {
        let many = (0..<40).map { Self.nutritious("\($0)", Self.open) }
        XCTAssertEqual(model.openNutrition(of: many.flatMap(\.variants)).count, 30)
        XCTAssertEqual(model.openNutrition(of: [Self.nutritious("a", Self.full()), Self.nutritious("b", nil)].flatMap(\.variants)), [])
        XCTAssertEqual(model.openNutrition(of: pie.variants + pie.variants).count, 1)
    }

    // MARK: Words

    /// Whatever the region of the phone that runs the tests.
    private func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "[\\x{202f}\\x{a0}]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?<=\\d)[., ](?=\\d{3})", with: ",", options: .regularExpression)
    }

    func testNumbersAreRounded() {
        XCTAssertEqual(plain(NutritionText.calories(1846, isEstimated: true)), "~1,850 kcal")
        XCTAssertEqual(plain(NutritionText.calories(514, isEstimated: false)), "510 kcal")
        XCTAssertEqual(plain(NutritionText.calories(3, isEstimated: false)), "<10 kcal")
        XCTAssertEqual(plain(NutritionText.calories(0, isEstimated: true)), "0 kcal")
        XCTAssertEqual(plain(NutritionText.grams(85.5)), "86 g")
        XCTAssertEqual(plain(NutritionText.grams(0.3)), "<1 g")
        XCTAssertEqual(plain(NutritionText.spokenCalories(1846, isEstimated: true)), "about 1,850 kilocalories")
        XCTAssertEqual(plain(NutritionText.spokenCalories(3, isEstimated: true)), "less than 10 kilocalories")
        XCTAssertEqual(plain(NutritionText.spokenGrams(85.5)), "86 grams")
    }

    func testWhatIsMissingIsSaid() {
        let content = FakeRecipeService.content
        XCTAssertNil(NutritionText.missing(Self.full(), in: content))
        XCTAssertEqual(NutritionText.missing(Self.partial(), in: content), "not counted: Brânză telemea")
        XCTAssertEqual(NutritionText.missing(Self.partial(.noAmount), in: content), "not counted: Brânză telemea")
        // A little pepper: only its own line says so.
        var pepper = Self.full()
        pepper.lines[1] = .init(missing: .noAmount)
        XCTAssertNil(NutritionText.missing(pepper, in: content))
        // The server doesn't say what.
        var odd = Self.full()
        odd.isIncomplete = true
        XCTAssertEqual(NutritionText.missing(odd, in: content), "some ingredients aren't counted")
        func many(_ names: String) -> String? {
            let foods = names.map { Ingredient(name: String($0), quantity: nil, unit: nil, allergens: [], productID: nil) }
            let nutrition = RecipeNutrition(isIncomplete: true, lines: foods.map { _ in .init(missing: .noAmount) })
            return NutritionText.missing(nutrition, in: RecipeContent(servings: 1, totalMinutes: 1, ingredients: foods, steps: []))
        }
        XCTAssertEqual(many("abcd"), "not counted: a, b, c, and d")
        XCTAssertEqual(many("abcde"), "not counted: a, b, c, and 2 more")
        XCTAssertEqual(many("aa"), "not counted: a")
    }

    func testWhatCameOfItIsWhatTheCardSays() {
        func said(_ numbers: RecipeNutrition?...) -> String {
            NutritionText.outcome(of: numbers.map { Self.nutritious("Pie", $0).variants[0].current })
        }
        let stuck = RecipeNutrition(isEstimated: true, isIncomplete: true, lines: [.init(missing: .noValue), .init(source: .label, kcal: 0)])
        XCTAssertEqual(said(Self.full()), "Nutrition is worked out")
        XCTAssertEqual(said(Self.full(), Self.full()), "Nutrition is worked out")
        XCTAssertEqual(said(Self.partial()), "Nutrition is worked out, not counted: Brânză telemea")
        XCTAssertEqual(said(stuck), "Nutrition can't be worked out")
        XCTAssertEqual(said(stuck, nil), "Nutrition can't be worked out")
        for other in [Self.partial(), stuck, nil] {
            XCTAssertEqual(said(Self.full(), other), "Nutrition is worked out, some ingredients aren't counted")
        }
    }

    func testAnIngredientSaysWhereItsValueIsFrom() {
        func note(_ line: RecipeNutrition.Line) -> String { NutritionText.note(line) }
        XCTAssertEqual(note(.init(source: .openFoodFacts, kcal: 5)), "Open Food Facts")
        XCTAssertEqual(note(.init(source: .label, isEstimated: true, kcal: 5)), "from the label, partly estimated")
        XCTAssertEqual(note(.init(source: .estimate, isEstimated: true, kcal: 5, isLeftInPan: true)), "estimated · only a part counts, the rest stays in the pan")
        XCTAssertEqual(note(.init(kcal: 5)), "")
        XCTAssertEqual(note(.init(missing: .noWeight)), "not counted: its weight isn't known")
        XCTAssertEqual(note(.init(missing: .notEstimated)), "not estimated yet")
    }

    func testWhatShows() {
        let stuck = RecipeNutrition(isEstimated: true, isIncomplete: true, lines: [.init(missing: .noValue)])
        XCTAssertTrue(NutritionCard.shows(Self.open, canAsk: true))
        XCTAssertFalse(NutritionCard.shows(Self.open, canAsk: false), "In the history nobody can be asked")
        XCTAssertTrue(NutritionCard.shows(stuck, canAsk: false))
        XCTAssertTrue(NutritionSection.shows(stuck), "It says why")
        XCTAssertFalse(NutritionSection.shows(Self.open))
        XCTAssertTrue(NutritionSection.shows(Self.partial()))
    }

    // MARK: A day

    private let ana = UUID(), mihai = UUID(), ioana = UUID()
    private let lunch = MealPlace(day: Day(), meal: .lunch), dinner = MealPlace(day: Day(), meal: .dinner)
    private let stew = UUID(), roast = UUID(), lentils = UUID()
    private lazy var home: Set<UUID> = [ana, mihai, ioana]

    private func dish(_ place: MealPlace, _ recipe: UUID?, for people: Set<UUID>? = nil, without away: Set<UUID> = []) -> PlannedMeal {
        PlannedMeal(id: UUID(), place: place, dish: people == nil ? 0 : 1, forPeople: people, variantID: recipe, servings: 3, leftOut: away)
    }

    private func groups(_ meals: [[PlannedMeal]], gone: Set<UUID> = [], _ numbers: [UUID: RecipeNutrition]? = nil) -> [DayNutrition.Group] {
        let numbers = numbers ?? [stew: Self.full(500, protein: 30), roast: Self.full(700, protein: 40), lentils: Self.full(400, protein: 10)]
        return DayNutrition.groups(of: meals.compactMap { MealTable($0, members: home, gone: gone) }, gone: gone) { $0.variantID.flatMap { numbers[$0] } }
    }

    private var household: HouseholdInfo {
        HouseholdInfo(id: UUID(), name: "P", members: [(ana, "Ana"), (mihai, "Mihai"), (ioana, "Ioana")].map {
            HouseholdMember(userID: $0.0, displayName: $0.1, role: .member, needs: MemberNeeds())
        }, currentUserID: ana)
    }

    private func lines(_ groups: [DayNutrition.Group]) -> [String] {
        groups.map { plain(NutritionText.line($0, in: household, total: NutritionText.total($0.total))) }
    }

    func testEveryoneEatsTheSame() throws {
        let day = groups([[dish(lunch, stew)], [dish(dinner, roast)]])
        XCTAssertEqual(day.map(\.people), [nil])
        XCTAssertEqual(day.map(\.total.values.kcal), [1200], "One serving each, not three")
        XCTAssertEqual(lines(day), ["~1,200 kcal · 70 g protein per person"])
        XCTAssertEqual(
            plain(NutritionText.spoken(try XCTUnwrap(day.first), in: household)), "One serving of each dish: about 1,200 kilocalories, protein: 70 grams per person")
    }

    func testSomeoneHasAnotherDish() {
        let day = groups([[dish(lunch, stew)], [dish(dinner, roast), dish(dinner, lentils, for: [ioana])]])
        XCTAssertEqual(day.map(\.people), [[ana, mihai], [ioana]])
        XCTAssertEqual(day.map(\.total.values.kcal), [1200, 900])
        XCTAssertEqual(lines(day), ["For you and Mihai: ~1,200 kcal · 70 g protein", "For Ioana: ~900 kcal · 40 g protein"])
    }

    func testTheSameRecipeAsAnOwnDishIsTheSameFood() {
        XCTAssertEqual(groups([[dish(dinner, roast), dish(dinner, roast, for: [ioana])]]).map(\.people), [nil])
    }

    func testSomeoneIsntEatingAtAMeal() {
        let day = groups([[dish(lunch, stew, without: [mihai])], [dish(dinner, roast)]])
        XCTAssertEqual(day.map(\.people), [[ana, ioana], [mihai]])
        XCTAssertEqual(day.map(\.total.values.kcal), [1200, 700])
        XCTAssertEqual(day.map(\.total.without), [[], []], "Not eating isn't a missing number")
        // All day: no line for them, and the others are named.
        let away = groups([[dish(lunch, stew, without: [mihai])]])
        XCTAssertEqual(away.map(\.people), [[ana, ioana]])
    }

    func testWhatHasNoNumbersIsNamed() {
        let day = groups([[dish(lunch, nil)], [dish(dinner, roast)]])
        XCTAssertEqual(day.map(\.total.without), [[.lunch]])
        XCTAssertEqual(day.map { NutritionText.missing($0.total) }, ["lunch: calories not known"])
        let open = groups([[dish(lunch, stew)], [dish(dinner, roast)]], [stew: Self.open, roast: Self.partial()])
        XCTAssertEqual(open.map(\.total.values.kcal), [300])
        XCTAssertEqual(open.map { NutritionText.missing($0.total) }, ["lunch: calories not known · some ingredients aren't counted"])
        XCTAssertEqual(groups([[dish(lunch, stew)], [dish(dinner, roast)]], [stew: Self.open]), [], "No total of nothing")
        XCTAssertEqual(groups([[dish(lunch, stew)]]).map { NutritionText.missing($0.total) }, [nil])
    }

    /// One estimated or incomplete dish is enough, whichever comes first.
    func testADayIsAsSureAsItsLeastSureDish() {
        let label = RecipeNutrition(perServing: .init(kcal: 700, protein: 40), lines: [.init(source: .label, kcal: 700)])
        func day(_ first: RecipeNutrition, _ second: RecipeNutrition) -> [String?] {
            groups([[dish(lunch, stew)], [dish(dinner, roast)]], [stew: first, roast: second]).flatMap {
                [plain(NutritionText.total($0.total)), NutritionText.missing($0.total)]
            }
        }
        XCTAssertEqual(day(label, label), ["1,400 kcal · 80 g protein", nil])
        for (first, second) in [(Self.full(), label), (label, Self.full())] {
            XCTAssertEqual(day(first, second), ["~1,210 kcal · 60 g protein", nil])
        }
        for (first, second) in [(Self.partial(), Self.full()), (Self.full(), Self.partial())] {
            XCTAssertEqual(day(first, second), ["~810 kcal · 40 g protein", "some ingredients aren't counted"])
        }
    }

    func testCookedMealsCountForThoseWhoAteThem() {
        var cooked = dish(lunch, stew)
        (cooked.isCooked, cooked.eaters) = (true, [ana])
        let day = groups([[cooked], [dish(dinner, roast)]])
        XCTAssertEqual(day.map(\.people), [[mihai, ioana], [ana]])
        XCTAssertEqual(day.map(\.total.values.kcal), [700, 1200])
    }

    func testWhoLeftHasNoLine() {
        home.remove(ioana)
        var cooked = dish(lunch, stew), later = dish(dinner, roast)
        (cooked.isCooked, cooked.eaters) = (true, [ana, mihai, ioana])
        (later.isCooked, later.eaters) = (true, [ana, mihai])
        let day = groups([[cooked, dish(lunch, lentils, for: [ioana])], [later]], gone: [ioana])
        XCTAssertEqual(day.map(\.people), [nil])
        XCTAssertEqual(day.map(\.total.values.kcal), [1200])
        home = []
        XCTAssertEqual(groups([[dish(lunch, stew)]]), [], "Not before the household is known")
    }

    /// Whatever is on the table, each has one line at most, and it is the sum of their own dishes.
    func testEveryoneIsInOneGroupWithTheirOwnSum() {
        var random = Seeded(state: 37)
        let recipes = [stew, roast, lentils], kcal = [stew: 500.0, roast: 700, lentils: 400]
        for _ in 0..<300 {
            let meals = [lunch, dinner].map { place -> [PlannedMeal] in
                let own = home.filter { _ in Bool.random(using: &random) }.prefix(1), away = home.subtracting(own).filter { _ in Int.random(in: 0..<4, using: &random) == 0 }
                return [dish(place, recipes.randomElement(using: &random), without: away)] + own.map { dish(place, recipes.randomElement(using: &random), for: [$0]) }
            }
            let tables = meals.map { MealTable($0, members: home)! }, day = groups(meals)
            for person in home {
                let mine = day.filter { $0.people?.contains(person) ?? true }
                let sum = DayNutrition.dishes(of: person, at: tables).reduce(0) { $0 + kcal[$1.variantID!]! }
                XCTAssertEqual(mine.map(\.total.values.kcal), sum == 0 ? [] : [sum])
            }
        }
    }

    func testThePlanCountsWhatItShows() async {
        let service = FakePlanService(), plan = PlanModel(service: service, store: UserDefaults(suiteName: UUID().uuidString)!)
        let all = home
        plan.members = { all }
        service.sample.members = all
        let first = Self.nutritious("Stew", Self.full(500)), second = Self.nutritious("Roast", Self.full(700))
        let tomorrow = MealPlace(day: Day().adding(days: 1), meal: .lunch)
        service.saved = [dish(dinner, first.variants[0].id), dish(tomorrow, second.variants[0].id)]
        await plan.load()
        func totals(_ recipes: [Recipe]) -> [Double] {
            plan.nutrition(on: dinner.day, PlanStock(plan.meals, recipes: recipes, pantry: nil)).map(\.total.values.kcal)
        }
        XCTAssertEqual(totals([first, second]), [500], "Only of that day")
        XCTAssertEqual(totals([second]), [], "Its recipe isn't there")
        // Changed on another phone.
        service.saved = [dish(dinner, second.variants[0].id)]
        await plan.load()
        XCTAssertEqual(totals([first, second]), [700])
    }
}
