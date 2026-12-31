import XCTest
@testable import Merinde

/// Several dishes at one meal, each for other people.
@MainActor
final class SeparateFoodTests: XCTestCase {
    private let fake = FakePlanService(), fakeRecipes = FakeRecipeService()
    private lazy var plan = PlanModel(service: fake, store: UserDefaults(suiteName: UUID().uuidString)!)
    private lazy var recipes = RecipesModel(service: fakeRecipes)
    private let ana = UUID(), mihai = UUID(), ioana = UUID(), dan = UUID()
    private var home: Set<UUID> = []
    private var outcomes: [PlanOutcome] = []
    private let dinner = MealPlace(day: Day(), meal: .dinner)
    private var roast = FakeRecipeService.recipe("Roast"), chickpeas = FakeRecipeService.recipe("Chickpeas"), soup = FakeRecipeService.recipe("Soup")

    override func setUp() async throws {
        home = [ana, mihai, ioana]
        plan.members = { [unowned self] in home }
        recipes.members = { [unowned self] in home }
        plan.onFinished = { [unowned self] in outcomes.append($0) }
        fake.sample.members = home
        // Ioana has her own, with nuts, which Mihai can't have.
        chickpeas.variants[0].current.checks = [FakeRecipeService.nuts(mihai)]
        fakeRecipes.saved = [roast, chickpeas, soup]
        fake.saved = [
            PlannedMeal(id: UUID(), place: dinner, variantID: roast.variants[0].id, servings: 2, timing: MealTiming(cook: ana)),
            PlannedMeal(id: UUID(), place: dinner, dish: 1, forPeople: [ioana], variantID: chickpeas.variants[0].id, servings: 1),
        ]
        await recipes.load()
        await plan.load()
    }

    private var allergies: [UUID: [String]] = [:]
    private var household: HouseholdInfo {
        let names = [ana: "Ana", mihai: "Mihai", ioana: "Ioana", dan: "Dan"]
        return HouseholdInfo(id: UUID(), name: "P", members: [ana, mihai, ioana, dan].filter(home.contains).map {
            HouseholdMember(userID: $0, displayName: names[$0]!, role: .member, needs: MemberNeeds(allergies: allergies[$0] ?? []))
        }, currentUserID: ana)
    }

    private var table: MealTable { plan.table(at: dinner)! }
    private var shared: PlannedMeal { plan.dishes(at: dinner)[0] }
    private var own: PlannedMeal { plan.dishes(at: dinner)[1] }
    private var eaters: [Set<UUID>?] { table.seats.map(\.eaters) }

    // MARK: Who eats what

    func testEveryoneHasOneDish() {
        XCTAssertEqual(eaters, [[ana, mihai], [ioana]])
        XCTAssertEqual(table.dish(of: mihai)?.id, shared.id)
        XCTAssertEqual(table.dish(of: ioana)?.id, own.id)
        XCTAssertEqual(plan.eaters(of: shared), [ana, mihai])
        XCTAssertEqual(plan.eaters(of: own), [ioana])
    }

    func testWhoJoinsGetsTheSharedDishUnlessItIsCooked() {
        home.insert(dan)
        XCTAssertEqual(eaters, [[ana, mihai, dan], [ioana]])
        fake.saved[0].isCooked = true
        fake.saved[0].eaters = [ana, mihai]
        let cooked = MealTable(fake.saved, members: home)!
        XCTAssertEqual(cooked.seats.map(\.eaters), [[ana, mihai], [ioana]])
        XCTAssertNil(cooked.dish(of: dan))
        XCTAssertTrue(cooked.people.contains(dan), "They sit at the table all the same")
        XCTAssertEqual(cooked.giving(.recipe(soup.variants[0].id), to: dan)?.own.map(\.people), [[ioana], [dan]])
    }

    func testWhoLeftIsOnNoDish() {
        plan.gone = { [ioana] in [ioana] }
        home.remove(ioana)
        XCTAssertEqual(eaters, [nil, []], "The shared dish is for everyone")
        XCTAssertEqual(table.own, [OwnWish(people: [])])
        XCTAssertEqual(plan.slot(replacing: shared).own, [], "Nothing is asked for nobody")
        XCTAssertEqual(plan.slot(replacing: shared).replaces.count, 2)
    }

    func testAsManyDishesAsThereAreCount() async {
        home.insert(dan)
        for (index, person) in [mihai, dan].enumerated() {
            fake.saved.append(PlannedMeal(
                id: UUID(), place: dinner, dish: index + 2, forPeople: [person], variantID: soup.variants[0].id, servings: 1))
        }
        await plan.load()
        XCTAssertEqual(eaters, [[ana], [ioana], [mihai], [dan]])
        XCTAssertEqual(plan.dishes(at: dinner).map(\.dish), [0, 1, 2, 3])
        XCTAssertNil(table.giving(.recipe(roast.variants[0].id), to: ana), "The server takes two")
        XCTAssertNotNil(table.giving(.dish(shared.id), to: dan))
        XCTAssertTrue(plan.keepApart(at: dinner, recipes, in: household).contains { $0.meal == own.id && $0.person == "Mihai" })
    }

    /// Whatever is changed one after the other, and saved as the server does.
    func testNobodyIsOnTwoDishesOrLost() async {
        // The same each time, so that a failure comes back.
        var random = Seeded(state: 133)
        for _ in 0..<300 {
            let person = home.randomElement(using: &random)!, now = table
            let foods: [MealTable.Food] = [.nothing, .recipe(soup.variants[0].id), .recipe(UUID())] + now.dishes.map { .dish($0.id) }
            let food = foods.randomElement(using: &random)!
            guard let choice = now.giving(food, to: person) else { continue }
            let saved = await plan.set([choice])
            XCTAssertEqual(saved, .all)
            let after = table, on = after.seats.compactMap(\.eaters)
            XCTAssertEqual(on.reduce(0) { $0 + $1.count }, on.reduce(into: Set()) { $0.formUnion($1) }.count, "On two dishes")
            if on.count == after.seats.count {
                XCTAssertEqual(on.reduce(into: after.leftOut) { $0.formUnion($1) }, home, "On none, and not left out")
            }
            XCTAssertLessThanOrEqual(after.seats.count, 3)
            XCTAssertEqual(after.dishes.first?.dish, 0)
            let others = home.subtracting([person])
            for other in others {
                XCTAssertEqual(after.dish(of: other)?.variantID, now.dish(of: other)?.variantID, "Only the one who was tapped moves")
            }
            switch food {
            case .nothing: XCTAssertNil(after.dish(of: person))
            case .recipe(let variant): XCTAssertEqual(after.dish(of: person)?.variantID, variant)
            case .dish(let id): XCTAssertEqual(after.dish(of: person)?.variantID, now.dishes.first { $0.id == id }?.variantID)
            }
        }
    }

    // MARK: Giving someone something else

    /// The server works them out for the new people, or keeps the number someone chose.
    func testServingsArentSentWhenADishGetsOtherPeople() {
        var choice = table.giving(.dish(shared.id), to: ioana)
        XCTAssertEqual(choice?.shared, DishChoice(food: .stays(shared.id)))
        XCTAssertEqual(choice?.own, [], "Nobody is left for hers")
        XCTAssertEqual(Set(choice?.slot.replaces ?? []), [shared.id, own.id])
        fake.saved[0] = PlannedMeal(id: shared.id, place: dinner, variantID: roast.variants[0].id, servings: 6)
        choice = MealTable(fake.saved, members: home)!.giving(.dish(shared.id), to: ioana)
        XCTAssertNil(choice?.shared.servings)
    }

    func testNotEatingLeavesSomeoneOutByName() {
        let choice = table.giving(.nothing, to: mihai)
        XCTAssertEqual(choice?.slot.leftOut, [mihai])
        XCTAssertEqual(choice?.shared, DishChoice(food: .stays(shared.id)))
        XCTAssertEqual(choice?.own, [DishChoice(food: .stays(own.id), people: [ioana])])
    }

    func testTheLastOneCantStopEating() {
        let alone = MealTable([PlannedMeal(id: UUID(), place: dinner, variantID: UUID(), servings: 1, leftOut: [mihai, ioana])], members: home)!
        XCTAssertNil(alone.giving(.nothing, to: ana), "It would be for everyone again")
    }

    func testNobodyMovesToACookedDishOrOffIt() {
        fake.saved[1].isCooked = true
        fake.saved[1].eaters = [ioana]
        let table = MealTable(fake.saved, members: home)!
        XCTAssertNil(table.giving(.recipe(soup.variants[0].id), to: ioana))
        XCTAssertNil(table.giving(.dish(own.id), to: mihai))
        XCTAssertNil(table.replacing(own.id, with: soup.variants[0].id))
        // The rest can change, and the cooked one is sent only by its id.
        let choice = table.giving(.recipe(soup.variants[0].id), to: mihai)
        XCTAssertEqual(choice?.own, [
            DishChoice(food: .stays(own.id)), DishChoice(food: .recipe(soup.variants[0].id), people: [mihai]),
        ])
    }

    func testAnotherRecipeForOneDishKeepsTheOthers() async {
        let choice = table.replacing(own.id, with: soup.variants[0].id)!, before = shared.id
        let saved = await plan.set([choice])
        XCTAssertEqual(saved, .all)
        XCTAssertEqual(plan.dishes(at: dinner).map(\.variantID), [roast.variants[0].id, soup.variants[0].id])
        XCTAssertEqual(shared.id, before)
        XCTAssertEqual(eaters, [[ana, mihai], [ioana]])
    }

    func testAMealSomeoneElseChangedStays() async {
        let seen = plan.dishes(at: dinner).map(\.id)
        // On their phone, and this one hasn't heard.
        fake.saved[1] = PlannedMeal(id: UUID(), place: dinner, dish: 1, forPeople: [ioana, mihai], variantID: soup.variants[0].id, servings: 2)
        let theirs = fake.saved
        var saved = await plan.change(dinner, dishes: seen, seen: nil, question: { nil }, isThere: { _ in false }) { [ana] in $0.giving(.nothing, to: ana) }
        XCTAssertEqual(saved, .notAll)
        XCTAssertEqual(fake.saved, theirs)
        XCTAssertEqual(outcomes.last?.result.kept, [dinner])
        XCTAssertEqual(eaters, [[ana], [ioana, mihai]])
        // It has by now, but the person tapped before that.
        let sent = fake.choices.count
        saved = await plan.change(dinner, dishes: seen, seen: nil, question: { nil }, isThere: { _ in false }) { [ana] in $0.giving(.nothing, to: ana) }
        XCTAssertEqual(saved, .notAll)
        XCTAssertEqual(fake.choices.count, sent, "Nothing is sent")
        XCTAssertEqual(outcomes.count, 2)
    }

    // MARK: Keep them apart

    /// Another recipe for a planned dish, or none: it was deleted.
    private func give(_ variant: RecipeVariant.ID?, to index: Int) {
        let old = fake.saved[index]
        fake.saved[index] = PlannedMeal(
            id: old.id, place: old.place, dish: old.dish, forPeople: old.forPeople, variantID: variant, servings: old.servings, leftOut: old.leftOut,
            timing: old.timing)
        (fake.saved[index].isCooked, fake.saved[index].eaters) = (old.isCooked, old.eaters)
    }

    private var apart: [KeepApart] { plan.keepApart(at: dinner, recipes, in: household) }

    private func setChecks(_ checks: [MemberCheck], on recipe: Recipe) async {
        for index in fakeRecipes.saved.indices where fakeRecipes.saved[index].id == recipe.id { fakeRecipes.saved[index].variants[0].current.checks = checks }
        await recipes.load()
    }

    func testAnOwnDishIsKeptApartFromTheOthers() {
        XCTAssertEqual(apart.map(\.meal), [own.id])
        XCTAssertEqual(apart.map(\.sentence), ["The dish for Ioana has nuts, and Mihai is allergic."])
        XCTAssertEqual(apart.map(\.notice), [AllergyCheck.Notice(isConflict: true, text: "keep apart: nuts (Mihai)")])
    }

    func testTheSharedDishIsKeptApartFromAnOwnOne() async {
        await setChecks([], on: chickpeas)
        XCTAssertEqual(apart, [])
        await setChecks([FakeRecipeService.nuts(ioana)], on: roast)
        XCTAssertEqual(apart.map(\.sentence), ["The shared dish has nuts, and Ioana is allergic."])
        // She doesn't eat it, so there is no other warning.
        let stock = PlanStock(plan.meals, recipes: recipes.recipes, pantry: nil)
        XCTAssertTrue(stock.dishes.allSatisfy { plan.check($0, in: household).notices.isEmpty })
    }

    func testWhatNobodyCouldCheckIsSaidToo() async {
        await setChecks([MemberCheck(userID: mihai, conflicts: FakeRecipeService.nuts(mihai).conflicts, unchecked: ["kiwi"])], on: chickpeas)
        XCTAssertEqual(apart.map(\.isConflict), [true, false])
        XCTAssertEqual(apart.last?.sentence, "The dish for Ioana may contain kiwi, and Mihai is allergic.")
    }

    func testWhoJoinedAfterCookingCountsToo() async {
        fake.saved[0].isCooked = true
        fake.saved[0].eaters = [ana, mihai]
        await plan.load()
        home.insert(dan)
        await setChecks([FakeRecipeService.nuts(dan)], on: roast)
        XCTAssertEqual(apart.filter { $0.meal == shared.id }.map(\.person), ["Dan"])
    }

    func testItIsSaidBeforeTheHouseholdIsKnown() async {
        await setChecks([FakeRecipeService.nuts(ioana)], on: roast)
        let known = household
        home = []
        let found = plan.keepApart(at: dinner, recipes, in: known)
        XCTAssertEqual(Set(found.map(\.sentence)), [
            "The shared dish has nuts, and Ioana is allergic.", "The dish for Ioana has nuts, and Mihai is allergic.",
        ])
    }

    func testWhoIsntAtTheMealDoesntCount() async {
        fake.saved[0].leftOut = [mihai]
        await plan.load()
        XCTAssertEqual(apart, [])
    }

    func testAMealOfOneDishHasNothingToKeepApart() async {
        fake.saved = [PlannedMeal(id: UUID(), place: dinner, variantID: chickpeas.variants[0].id, servings: 2, leftOut: [mihai])]
        await plan.load()
        XCTAssertEqual(apart, [])
    }

    func testAnOwnDishWarnsForWhoEatsIt() async {
        await setChecks([FakeRecipeService.nuts(ioana), FakeRecipeService.nuts(ana)], on: chickpeas)
        let dish = PlanStock(plan.meals, recipes: recipes.recipes, pantry: nil).dishes[1]
        XCTAssertEqual(plan.check(dish, in: household).warnings.map(\.id), [ioana])
        guard case .planned(_, let meal) = plan.route(to: chickpeas.id, chickpeas.variants[0], for: own) else { return XCTFail() }
        XCTAssertEqual(plan.leavesOut(meal), [ana, mihai], "The recipe opens for her only")
    }

    func testADishWhoseRecipeIsntHereCantBeChecked() async {
        give(UUID(), to: 1)
        await plan.load()
        XCTAssertEqual(apart, [], "Nobody else has an allergy")
        allergies = [mihai: ["nuts"]]
        XCTAssertEqual(apart.map(\.sentence), ["The dish for Ioana can't be checked."])
        XCTAssertEqual(apart.map(\.notice), [AllergyCheck.Notice(isConflict: false, text: "The dish for Ioana can't be checked")])
        // Deleted, it can't be either.
        give(nil, to: 1)
        await plan.load()
        XCTAssertEqual(apart.count, 1)
        // What only she can't have is no reason: she eats it.
        allergies = [ioana: ["nuts"]]
        XCTAssertFalse(apart.contains { $0.meal == own.id })
        allergies = [:]
        // Before the household is known, or for someone it doesn't list yet, nobody can say.
        XCTAssertEqual(plan.keepApart(at: dinner, recipes, in: nil).map(\.sentence), ["The dish for Member can't be checked."])
        let known = household
        home.insert(dan)
        XCTAssertEqual(plan.keepApart(at: dinner, recipes, in: known).count, 1)
        // While the recipes are read for the first time, nothing is said.
        XCTAssertEqual(plan.keepApart(at: dinner, RecipesModel(service: fakeRecipes), in: nil), [])
    }

    func testEachPersonsRowSaysWhatIsntSafeForThem() async {
        await setChecks([FakeRecipeService.nuts(ioana), FakeRecipeService.nuts(mihai)], on: chickpeas)
        XCTAssertEqual(recipes.check(own, for: [ioana], in: household).notices, [AllergyCheck.Notice(isConflict: true, text: "Ioana: nuts")])
        XCTAssertEqual(recipes.check(shared, for: [mihai], in: household).notices, [])
        allergies = [ioana: ["milk"]]
        give(nil, to: 1)
        await plan.load()
        XCTAssertEqual(recipes.check(own, for: [ioana], in: household).notices, [AllergyCheck.Notice(isConflict: false, text: "check: milk (Ioana)")])
    }

    // MARK: A recipe that is open while the plan changes

    private func open(_ recipe: Recipe, _ dish: PlannedMeal) -> OpenMeal {
        guard case .planned(_, let meal) = plan.route(to: recipe.id, recipe.variants[0], for: dish) else { fatalError() }
        return meal
    }

    private func warned(_ recipe: Recipe, _ open: OpenMeal) -> [UUID] {
        recipes.check(recipes.recipe(recipe.id)!.variants[0], of: recipe.id, meal: plan.leavesOut(open), in: household).warnings.map(\.id)
    }

    /// As the page does it.
    private func reload(_ open: inout OpenMeal) async {
        let before = plan.leftOut(of: open)
        await plan.load()
        open.planChanged(from: before, to: plan.leftOut(of: open))
    }

    func testWhoLosesTheirOwnDishIsWarnedOnTheOpenSharedOne() async {
        await setChecks([FakeRecipeService.nuts(ioana)], on: roast)
        var page = open(roast, shared)
        XCTAssertEqual(warned(roast, page), [])
        fake.saved.removeLast()
        await reload(&page)
        XCTAssertEqual(warned(roast, page), [ioana])
        XCTAssertEqual(recipes.eaters(of: roast.id, meal: plan.leavesOut(page)), nil, "A change asked for there is for her too")
        XCTAssertNil(plan.separate(page))
    }

    func testWhoGetsTheSameDishIsWarnedOnIt() async {
        var page = open(chickpeas, own)
        XCTAssertEqual(warned(chickpeas, page), [])
        // Saved with one more person, it has a new id.
        fake.saved[1] = PlannedMeal(id: UUID(), place: dinner, dish: 1, forPeople: [ioana, mihai], variantID: chickpeas.variants[0].id, servings: 2)
        await reload(&page)
        XCTAssertEqual(warned(chickpeas, page), [mihai])
        XCTAssertEqual(plan.leavesOut(page), [ana])
        XCTAssertEqual(plan.separate(page)?.eaters, [ioana, mihai])
        XCTAssertEqual(recipes.eaters(of: chickpeas.id, meal: plan.leavesOut(page)), [ioana, mihai])
    }

    func testWhoWasTappedStaysOutUntilThePlanGivesThemTheDish() async {
        await setChecks([FakeRecipeService.nuts(mihai), FakeRecipeService.nuts(ioana)], on: roast)
        var page = open(roast, shared)
        page.leaveOut(mihai)
        // Someone else gets it: he stays out.
        fake.saved.removeLast()
        await reload(&page)
        XCTAssertEqual(warned(roast, page), [ioana])
        // Undo is for him only while others have their own.
        page.countTapped()
        XCTAssertEqual(Set(warned(roast, page)), [mihai, ioana])
        // He has another dish for a while, and is back on this one.
        page.leaveOut(mihai)
        fake.saved.append(PlannedMeal(id: UUID(), place: dinner, dish: 1, forPeople: [mihai], variantID: soup.variants[0].id, servings: 1))
        await reload(&page)
        fake.saved.removeLast()
        await reload(&page)
        XCTAssertEqual(Set(warned(roast, page)), [mihai, ioana])
    }

    func testADishThatIsGoneIsForEveryone() async {
        await setChecks([FakeRecipeService.nuts(ana), FakeRecipeService.nuts(mihai)], on: chickpeas)
        var page = open(chickpeas, own)
        // Another recipe took its place, under any id.
        give(soup.variants[0].id, to: 1)
        await reload(&page)
        XCTAssertEqual(plan.leavesOut(page), [])
        XCTAssertEqual(Set(warned(chickpeas, page)), [ana, mihai])
        // The one picked on the page instead is hers again.
        XCTAssertEqual(plan.leavesOut(page, showing: soup.variants[0].id), [ana, mihai])
        // At another meal it is another dish.
        fake.saved[1] = PlannedMeal(id: UUID(), place: MealPlace(day: Day(), meal: .lunch), variantID: chickpeas.variants[0].id, servings: 1, leftOut: [mihai])
        await reload(&page)
        XCTAssertEqual(plan.leavesOut(page), [])
    }

    /// Ana and Mihai have one variant of a recipe, and Ioana another.
    private func planTwoVariants() async -> (theirs: RecipeVariant, hers: RecipeVariant) {
        var recipe = roast
        recipe.variants.append(FakeRecipeService.variant("Without meat"))
        fakeRecipes.saved[0] = recipe
        give(recipe.variants[1].id, to: 1)
        // The first of the same variant in the plan is another day's.
        let lunch = MealPlace(day: Day(), meal: .lunch)
        fake.saved += recipe.variants.map { PlannedMeal(id: UUID(), place: lunch, dish: $0.id == recipe.variants[0].id ? 0 : 1, variantID: $0.id, servings: 3) }
        await recipes.load()
        await plan.load()
        return (recipe.variants[0], recipe.variants[1])
    }

    func testAnotherVariantOfTheMealIsForThoseWhoHaveIt() async {
        let (theirs, hers) = await planTwoVariants()
        let dishes = plan.dishes(at: dinner), all: [(RecipeVariant, PlannedMeal, Set<UUID>)] = [(theirs, dishes[0], [ana, mihai]), (hers, dishes[1], [ioana])]
        for (opened, dish, _) in all {
            guard case .planned(_, let page) = plan.route(to: roast.id, opened, for: dish) else { return XCTFail() }
            for (shown, its, eaters) in all {
                let about = "\(opened.name), showing \(shown.name)", leavesOut = plan.leavesOut(page, showing: shown.id)
                XCTAssertEqual(leavesOut, home.subtracting(eaters), about)
                XCTAssertEqual(plan.separate(page, showing: shown.id)?.dish.id, its.id, about)
                XCTAssertEqual(plan.separate(page, showing: shown.id)?.eaters, eaters, about)
                XCTAssertEqual(recipes.eaters(of: roast.id, meal: leavesOut), eaters, about)
                fakeRecipes.edits = [.success(FakeRecipeService.edited(shown))]
                recipes.change(roast.id, shown, text: "add peanut sauce to \(about)", meal: leavesOut)
                await recipes.waitForJobs()
                XCTAssertEqual(fakeRecipes.editRequests.last?.eaters, eaters, about)
                XCTAssertEqual(plan.target(of: page, showing: shown.id), .dish(Cooking.Meal(its)), about)
            }
        }
    }

    func testAnAllergyIsWarnedAboutOnTheVariantOfWhoeverHasIt() async {
        let (theirs, hers) = await planTwoVariants()
        fakeRecipes.saved[0].variants[0].current.checks = [FakeRecipeService.nuts(mihai), FakeRecipeService.nuts(ioana)]
        await recipes.load()
        guard case .planned(_, let page) = plan.route(to: roast.id, hers, for: own) else { return XCTFail() }
        let shown = recipes.variant(theirs.id)
        let check = recipes.check(shown, of: roast.id, meal: plan.leavesOut(page, showing: theirs.id), in: household)
        XCTAssertEqual(check.warnings.map(\.id), [mihai])
    }

    func testAVariantThatIsntPlannedIsForThePeopleOfTheOpenedDish() async {
        let (theirs, hers) = await planTwoVariants()
        guard case .planned(_, let page) = plan.route(to: roast.id, hers, for: own) else { return XCTFail() }
        XCTAssertEqual(plan.leavesOut(page, showing: UUID()), [ana, mihai])
        XCTAssertEqual(plan.separate(page, showing: UUID())?.eaters, [ioana])
        // Two own dishes of the variant that is shown: everyone who has one.
        home.insert(dan)
        fake.saved.append(PlannedMeal(id: UUID(), place: dinner, dish: 2, forPeople: [dan], variantID: hers.id, servings: 1))
        await plan.load()
        guard case .planned(_, let other) = plan.route(to: roast.id, theirs, for: shared) else { return XCTFail() }
        XCTAssertEqual(plan.leavesOut(other, showing: hers.id), [ana, mihai])
        XCTAssertEqual(plan.separate(other, showing: hers.id)?.eaters, [ioana, dan])
        // Also when it is one of them that is open: a change of it is for both.
        XCTAssertEqual(plan.leavesOut(page, showing: hers.id), [ana, mihai])
        XCTAssertEqual(plan.separate(page, showing: hers.id)?.eaters, [ioana, dan])
        fakeRecipes.edits = [.success(FakeRecipeService.edited(hers))]
        recipes.change(roast.id, hers, text: "add peanuts", meal: plan.leavesOut(page, showing: hers.id))
        await recipes.waitForJobs()
        XCTAssertEqual(fakeRecipes.editRequests.last?.eaters, [ioana, dan])
        // "Cooked it" is about the one that was opened.
        let dans = plan.dishes(at: dinner)[2]
        guard case .planned(_, let his) = plan.route(to: roast.id, hers, for: dans) else { return XCTFail() }
        XCTAssertEqual(plan.dishes(of: his, showing: hers.id).map(\.id), [dans.id, own.id])
        XCTAssertEqual(plan.dishes(of: page, showing: hers.id).map(\.id), [own.id, dans.id])
    }

    func testTheSameRecipeOnTheSharedDishAndAnOwnOneIsForBoth() async {
        give(roast.variants[0].id, to: 1)
        await plan.load()
        for dish in [shared, own] {
            guard case .planned(_, let page) = plan.route(to: roast.id, roast.variants[0], for: dish) else { return XCTFail() }
            XCTAssertEqual(plan.leavesOut(page, showing: roast.variants[0].id), [])
            XCTAssertEqual(plan.separate(page, showing: roast.variants[0].id)?.dish.isShared, true, "Not only for Ioana")
            XCTAssertEqual(plan.dishes(of: page).first?.id, dish.id)
        }
    }

    func testAnotherVariantStartsAtTheServingsOfItsDish() async {
        let (theirs, hers) = await planTwoVariants()
        guard case .planned(_, var page) = plan.route(to: roast.id, hers, for: own) else { return XCTFail() }
        func shown(_ variant: RecipeVariant) -> Int { recipes.servings(of: variant, meal: page) }
        page.show(hers, planned: plan.servings(of: page, showing: hers.id))
        XCTAssertEqual(shown(hers), 1)
        page.show(theirs, planned: plan.servings(of: page, showing: theirs.id))
        XCTAssertEqual(shown(theirs), 2)
        page.setServings(5, of: theirs)
        page.show(theirs, planned: 2)
        XCTAssertEqual(shown(theirs), 5, "Set by the person")
        // One that isn't planned there is as written.
        let other = FakeRecipeService.variant("Spicy")
        XCTAssertNil(plan.servings(of: page, showing: other.id))
        page.show(other, planned: nil)
        XCTAssertEqual(shown(other), other.current.content.servings)
        // Written for 8 now, it is still cooked for what the plan says. What someone set was about the old one.
        let bigger = RecipeVariant(id: theirs.id, name: theirs.name, current: RecipeVersion(
            id: UUID(), number: 2, content: theirs.current.content.scaled(to: 8), createdBy: nil, createdAt: Date(), changeNote: "For 8"))
        page.show(bigger, planned: 2)
        XCTAssertEqual(shown(bigger), 2)
    }

    func testADishWithoutPeopleIsForEveryone() async {
        let page = open(chickpeas, own)
        plan.gone = { [ioana] in [ioana] }
        home.remove(ioana)
        XCTAssertEqual(warned(chickpeas, page), [mihai])
    }

    // MARK: Taking dishes out, and Undo

    func testWithoutTheirDishSomeoneHasTheSharedOne() async {
        let before = plan.dishes(at: dinner), removed = own
        let isRemoved = await plan.remove([removed])
        XCTAssertTrue(isRemoved)
        XCTAssertEqual(plan.dishes(at: dinner).map(\.id), [before[0].id])
        XCTAssertNil(eaters[0] ?? nil, "Everyone")
        _ = await plan.putBack([removed])
        XCTAssertEqual(plan.dishes(at: dinner).map(\.variantID), before.map(\.variantID))
        XCTAssertEqual(eaters, [[ana, mihai], [ioana]])
        XCTAssertEqual(shared.id, before[0].id, "It never changed")
        XCTAssertEqual(fake.choices.last?[0].slot.replaces, [before[0].id])
    }

    func testWithoutTheSharedDishTheOwnOneTakesItsPlace() async {
        let before = plan.dishes(at: dinner), removed = shared
        _ = await plan.remove([removed])
        XCTAssertEqual(plan.dishes(at: dinner).map(\.id), [before[1].id])
        XCTAssertEqual(eaters, [[ioana]], "The others don't eat hers")
        XCTAssertEqual(shared.leftOut, [ana, mihai])
        _ = await plan.putBack([removed])
        XCTAssertEqual(plan.dishes(at: dinner).map(\.variantID), before.map(\.variantID))
        XCTAssertEqual(eaters, [[ana, mihai], [ioana]])
        XCTAssertEqual(shared.leftOut, [])
    }

    /// Before the server has answered, nobody may seem to eat what isn't theirs.
    func testTheSameShowsAtOnce() async {
        fake.whileWaiting = { @MainActor [self] in
            XCTAssertEqual(eaters, [[ioana]])
        }
        _ = await plan.remove([shared])
        fake.whileWaiting = nil
    }

    func testItAsksBeforeSomeoneIsBackOnTheSharedDish() async {
        func question() -> String? { table.questionBeforeRemoving(own, recipes, in: household) }
        XCTAssertNil(question())
        await setChecks([FakeRecipeService.nuts(ioana)], on: roast)
        XCTAssertNotNil(question())
        // She has eaten hers, but the other is still to come.
        fake.saved[1].isCooked = true
        fake.saved[1].eaters = [ioana]
        await plan.load()
        XCTAssertNotNil(question())
        // Its recipe was deleted.
        await setChecks([], on: roast)
        give(nil, to: 0)
        await plan.load()
        XCTAssertNotNil(question())
        // Nobody gets a cooked dish.
        fake.saved[0].isCooked = true
        fake.saved[0].eaters = [ana, mihai]
        await plan.load()
        XCTAssertNil(question())
    }

    func testUndoOfAWholeMealBringsBackEveryDishAndWhatWasCooked() async {
        fake.saved[1].isCooked = true
        fake.saved[1].eaters = [ioana]
        fake.saved[0].timing = MealTiming(ready: .at(TimeOfDay(minutes: 1200)), cook: mihai)
        await plan.load()
        let before = plan.dishes(at: dinner)
        _ = await plan.remove(before)
        XCTAssertTrue(plan.meals.isEmpty)
        let worked = await plan.putBack(before)
        XCTAssertTrue(worked)
        XCTAssertEqual(plan.dishes(at: dinner).map(\.variantID), before.map(\.variantID))
        XCTAssertEqual(plan.dishes(at: dinner).map(\.isCooked), [false, true])
        XCTAssertEqual(plan.dishes(at: dinner).map(\.forPeople), [nil, [ioana]])
        XCTAssertEqual(shared.timing, MealTiming(ready: .at(TimeOfDay(minutes: 1200)), cook: mihai))
        XCTAssertEqual(own.timing.cook, nil)
        // Once more has nothing to do.
        let sent = fake.choices.count
        _ = await plan.putBack(before)
        XCTAssertEqual(fake.choices.count, sent)
        XCTAssertEqual(outcomes.count, 0)
    }

    func testUndoLeavesWhatSomeoneElseDidMeanwhile() async {
        for index in 0...1 {
            let removed = plan.dishes(at: dinner)[index]
            _ = await plan.remove([removed])
            fake.saved[0] = PlannedMeal(id: UUID(), place: dinner, variantID: soup.variants[0].id, servings: 3)
            let theirs = fake.saved
            _ = await plan.putBack([removed])
            XCTAssertEqual(fake.saved, theirs)
            XCTAssertEqual(outcomes.last?.result.kept, [dinner])
            outcomes = []
            try? await setUp()
        }
    }

    func testAFailedRemovalShowsBothAgain() async {
        let before = plan.dishes(at: dinner)
        fake.saveError = URLError(.timedOut)
        for gone in [[before[0]], [before[1]], before] {
            let worked = await plan.remove(gone)
            XCTAssertFalse(worked)
            XCTAssertEqual(plan.dishes(at: dinner), before)
        }
    }

    /// Her recipe was deleted, so it can't come back.
    func testUndoWithoutARecipePutsHerOnTheSharedDish() async {
        fake.saved[1] = PlannedMeal(id: UUID(), place: dinner, dish: 1, forPeople: [ioana], variantID: nil, servings: 1)
        await plan.load()
        let before = plan.dishes(at: dinner)
        _ = await plan.remove(before)
        _ = await plan.putBack(before)
        XCTAssertEqual(plan.dishes(at: dinner).map(\.variantID), [roast.variants[0].id])
        XCTAssertNil(eaters[0], "Everyone, so she gets its warnings")
    }

    // MARK: The AI

    func testPlanningAgainKeepsWhoEatsSeparately() async {
        plan.planAgain([shared, own])
        await plan.wait()
        XCTAssertEqual(fake.requests.count, 1)
        XCTAssertEqual(fake.requests[0].slots.map(\.own), [[OwnWish(people: [ioana])]])
        XCTAssertEqual(fake.requests[0].slots[0].replaces.count, 2)
    }

    func testABlockedMealKeepsThemTooAndNobodyLeftOutHasADish() async {
        let dish = BlockedMeal.Dish(title: "Pie", checks: [MemberCheck(userID: ioana, unchecked: ["kiwi"])], eaters: [ioana])
        fake.answers = Array(repeating: .success(PlanResult(blocked: [BlockedMeal(place: dinner, dishes: [dish])])), count: 2)
        plan.planAgain([shared])
        await plan.wait()
        plan.planAgain(plan.blocked[0])
        await plan.wait()
        XCTAssertEqual(fake.requests.last?.slots.map(\.own), [[OwnWish(people: [ioana])]], "Once more, with the same people")
        let blocked = plan.blocked[0]
        XCTAssertEqual(blocked.own, [OwnWish(people: [ioana])])
        let found = blocked.found(in: household) { $0 }
        XCTAssertEqual(found.lines, ["Merinde can't be sure about “Pie”: kiwi (Ioana)."])
        XCTAssertEqual(found.canStayAway.map(\.id), [ioana])
        plan.planAgain(blocked, leavingOut: ioana)
        await plan.wait()
        XCTAssertEqual(fake.requests.last?.slots.map(\.own), [[]])
        XCTAssertEqual(fake.requests.last?.leftOut, [ioana])
    }

    func testWhatIsntFinishedCanBeAskedForAgain() async {
        let lunch = MealPlace(day: Day().adding(days: 1), meal: .lunch), snack = MealPlace(day: Day().adding(days: 2), meal: .snack)
        let slots = [lunch, snack].map { MealSlot($0, own: [OwnWish(people: [mihai], wish: "Soup")]) }
        fake.answers = [.success(PlanResult(failed: [lunch], tooMany: [snack]))]
        plan.plan(slots)
        await plan.wait()
        XCTAssertEqual(plan.unplanned, [UnplannedMeals(reason: .failed, slots: [slots[0]]), UnplannedMeals(reason: .tooMany, slots: [slots[1]])])
        XCTAssertNil(plan.job)
        plan.planAgain(plan.unplanned[0], PlanStock([], recipes: [], pantry: nil))
        XCTAssertEqual(plan.unplanned.map(\.reason), [.tooMany])
        await plan.wait()
        XCTAssertEqual(fake.requests.last?.slots, [MealSlot(lunch, own: [OwnWish(people: [mihai])])], "The setup has no wish for them")
        XCTAssertNotEqual(fake.calls[0], fake.calls[1], "Another request")
        plan.dismiss(plan.unplanned[0])
        XCTAssertTrue(plan.unplanned.isEmpty)
    }

    // MARK: Times, cooking and reminders

    func testTheTimeIsForTheMealAndTheCookForTheDish() async {
        _ = await plan.setTiming(TimingChange(ready: .never, cook: mihai), own.id)
        XCTAssertEqual(plan.dishes(at: dinner).map(\.timing), [MealTiming(ready: .never, cook: ana), MealTiming(ready: .never, cook: mihai)])
        fake.saveError = URLError(.timedOut)
        _ = await plan.setTiming(TimingChange(ready: .usual, cook: ana), own.id)
        XCTAssertEqual(plan.dishes(at: dinner).map(\.timing), [MealTiming(ready: .never, cook: ana), MealTiming(ready: .never, cook: mihai)])
    }

    func testOneReminderForAMealTheFirstToStart() async throws {
        fakeRecipes.saved[0].variants[0].current = .taking(30)
        fakeRecipes.saved[1].variants[0].current = .taking(100)
        await recipes.load()
        var home = household
        home.mealTimes = [.dinner: TimeOfDay(minutes: 1140)]
        let noon = TimeOfDay(minutes: 720).on(Day())
        func toStart() -> [String] { StartReminders.oneForEachMeal(plan.toStart(recipes, in: home), now: noon).map(\.title) }
        XCTAssertEqual(toStart(), ["Chickpeas"], "Nobody in particular cooks it, so Ana's phone tells too")
        _ = await plan.setTiming(TimingChange(cook: mihai), own.id)
        XCTAssertEqual(toStart(), ["Roast"], "That one is Mihai's to start")
        _ = await plan.setTiming(TimingChange(cook: ana), own.id)
        XCTAssertEqual(toStart(), ["Chickpeas"])
        // The chickpeas start at 17:10, the roast at 18:20.
        func left(_ dish: PlannedMeal, _ recipe: Recipe, isAside: Bool = false) -> [String] {
            var cooking = Cooking(recipe, recipe.variants[0], for: plan.opened(dish, recipe.variants[0]), recipes, plan, in: home, now: noon)
            cooking.asideSince = isAside ? noon : nil
            return plan.toStart(recipes, in: home, cooking: cooking).map(\.title)
        }
        XCTAssertEqual(left(own, fakeRecipes.saved[1]), [], "Whoever cooks the chickpeas is in the kitchen when the roast starts")
        XCTAssertEqual(left(own, fakeRecipes.saved[1], isAside: true), ["Roast"], "They may be anywhere")
        XCTAssertEqual(left(shared, fakeRecipes.saved[0]), ["Chickpeas"], "The roast went on first, and nobody has thought of the chickpeas")
        fake.saved.append(PlannedMeal(id: UUID(), place: MealPlace(day: dinner.day.adding(days: 1), meal: .dinner), variantID: chickpeas.variants[0].id, servings: 1))
        await plan.load()
        XCTAssertEqual(left(own, fakeRecipes.saved[1]), ["Chickpeas"], "Tomorrow's stays")
        fake.saved.removeLast()
        await plan.load()
        try await plan.setCooked(true, own.id)
        XCTAssertEqual(toStart(), ["Roast"], "The other is still to do")
    }

    func testADishPlannedTooLateDoesntSilenceTheOther() async throws {
        fakeRecipes.saved[0].variants[0].current = .taking(30)
        fakeRecipes.saved[1].variants[0].current = .taking(100)
        await recipes.load()
        var home = household
        home.mealTimes = [.dinner: TimeOfDay(minutes: 1140)]
        let scheduler = FakeScheduler(), store = UserDefaults(suiteName: UUID().uuidString)!
        var reminders = RemindersModel(scheduler: scheduler, store: store)
        await reminders.start(for: ana)
        func at(_ hour: Int, _ minute: Int) -> Date { TimeOfDay(minutes: hour * 60 + minute).on(Day()) }
        func tell(_ hour: Int, _ minute: Int) async -> [String] {
            await reminders.startsChanged(plan.toStart(recipes, in: home), now: at(hour, minute))
            return scheduler.scheduled.last!.map(\.title)
        }
        // The chickpeas are planned at 17:30, when they should have been started at 17:10. The roast starts at 18:20.
        var told = await tell(17, 30)
        XCTAssertEqual(told, ["Time to start: Roast"])
        told = await tell(18, 0)
        XCTAssertEqual(told, ["Time to start: Roast"], "Still")
        // It came, so that's it.
        told = await tell(18, 20)
        XCTAssertEqual(told, [])

        // Planned in time, the first one is told about, and there is no second reminder for the meal.
        await reminders.reset()
        await reminders.start(for: ana)
        told = await tell(12, 0)
        XCTAssertEqual(told, ["Time to start: Chickpeas"])
        reminders = RemindersModel(scheduler: scheduler, store: store)
        await reminders.start(for: ana)
        for minute in [10, 11, 40] {
            told = await tell(17, minute)
            XCTAssertEqual(told, [], "17:\(minute)")
        }
        // Put off, it comes again, and not the other one.
        await reminders.respond(.snooze, to: Reminder(kind: .start, day: Day(), minutes: 0, title: "T", body: "B", meal: own.id), for: ana, now: at(17, 41))
        XCTAssertEqual(scheduler.scheduled.last?.map(\.title), ["Time to start: Chickpeas"])

        // Reminders were off when the first should have come.
        await reminders.reset()
        await reminders.start(for: ana)
        _ = await tell(12, 0)
        scheduler.current = .denied
        await reminders.refresh(now: at(13, 0))
        scheduler.current = .allowed
        await reminders.refresh(now: at(17, 30))
        XCTAssertEqual(scheduler.scheduled.last?.map(\.title), ["Time to start: Roast"])
    }

    func testCookingMarksTheDishItWasOpenedFrom() async throws {
        fake.saved[1] = PlannedMeal(id: UUID(), place: dinner, dish: 1, forPeople: [ioana], variantID: roast.variants[0].id, servings: 1)
        await plan.load()
        XCTAssertEqual(CookedTarget.recipe(on: dinner.day).find(roast.variants[0].id, in: plan.meals)?.id, shared.id)
        let target = plan.target(of: plan.opened(own, roast.variants[0]), showing: roast.variants[0].id)
        let pantry = PantryModel(service: FakePantryService()), model = CookedModel(FakeRecipeService.content, servings: 1, for: target)
        let saved = await model.save(roast.variants[0].id, in: pantry, plan: plan)
        XCTAssertEqual(saved?.planned, own.id)
        XCTAssertEqual(plan.dishes(at: dinner).map(\.isCooked), [false, true])
        XCTAssertEqual(eaters, [[ana, mihai], [ioana]])
    }

    /// Everyone has roast: the shared one, Ioana's own and Mihai's own.
    func testSomeoneElsesDishIsNeverMarked() async throws {
        let variant = roast.variants[0], pantry = PantryModel(service: FakePantryService())
        func dish(_ index: Int, _ people: Set<UUID>) -> PlannedMeal {
            PlannedMeal(id: UUID(), place: dinner, dish: index, forPeople: people, variantID: variant.id, servings: 1)
        }
        fake.saved = [fake.saved[0], dish(1, [ioana]), dish(2, [mihai])]
        await plan.load()
        let mihais = plan.dishes(at: dinner)[2], page = plan.opened(mihais, variant)
        // Mihai's is removed while its page is open.
        fake.saved.removeLast()
        for isLoaded in [false, true] {
            if isLoaded { await plan.load() }
            let saved = await CookedModel(FakeRecipeService.content, servings: 1, for: plan.target(of: page, showing: variant.id))
                .save(variant.id, in: pantry, plan: plan)
            XCTAssertEqual(saved, CookedModel.Outcome())
            let cooking = Cooking(roast, variant, for: page, recipes, plan, in: household, now: Date())
            XCTAssertEqual(cooking.target, .dish(Cooking.Meal(mihais)))
        }
        XCTAssertEqual(fake.saved.map(\.isCooked), [false, false])
        // Saved again it has another id, and is still his.
        fake.saved.append(dish(1, [mihai]))
        await plan.load()
        let saved = await CookedModel(FakeRecipeService.content, servings: 1, for: .dish(Cooking.Meal(mihais))).save(variant.id, in: pantry, plan: plan)
        XCTAssertEqual(saved?.planned, fake.saved[2].id)
        XCTAssertEqual(fake.saved.map(\.isCooked), [false, false, true])
    }

    /// The page shows another variant than the meal has.
    func testAVariantTheMealDoesntHaveMarksNothing() async {
        let other = RecipeVariant(id: UUID(), name: "Spicy", current: roast.variants[0].current)
        let page = plan.opened(shared, roast.variants[0])
        XCTAssertEqual(plan.target(of: page, showing: other.id), .nothing)
        fake.saved.append(PlannedMeal(id: UUID(), place: MealPlace(day: dinner.day, meal: .lunch), variantID: other.id, servings: 1))
        await plan.load()
        XCTAssertEqual(plan.target(of: page, showing: other.id), .nothing, "Lunch has it")
        let cooking = Cooking(roast, other, for: page, recipes, plan, in: household, now: Date())
        XCTAssertEqual(cooking.target, .nothing)
    }

    func testEachDishTakesItsOwnFood() {
        let spinach = PantryItem(id: UUID(), name: "Spanac", amount: .quantity(500, .g), expiresOn: nil, isEstimated: false)
        let noon = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date())!
        let stock = PlanStock(plan.meals, recipes: recipes.recipes, pantry: [spinach], now: noon)
        // 250 g for two and 125 g for one, of 500 g; the cheese is missing for both.
        XCTAssertEqual(stock.dishes.map(\.stock?.missing), [1, 1])
        XCTAssertEqual(stock.needs.map(\.name), ["Brânză telemea"])
        XCTAssertEqual(stock.daysToCook, 1)
    }

    // MARK: Something else for someone

    private func sheet(for person: UUID) -> SomethingElseModel {
        SomethingElseModel(place: dinner, person: person, plan: plan, recipes: recipes, household: { [unowned self] in household })
    }

    private func written(_ checks: [MemberCheck] = []) -> RecipeVariant {
        var new = FakeRecipeService.variant("Without meat")
        new.current.checks = checks
        return new
    }

    func testAVariantIsWrittenForThemAloneAndPlanned() async {
        let new = written(), model = sheet(for: mihai)
        fakeRecipes.newVariants = [.success(NewVariantResult(variant: new, eaters: [mihai], checks: []))]
        let saved = await model.write("without meat", changing: roast.variants[0])
        XCTAssertEqual(saved, .all)
        XCTAssertEqual(fakeRecipes.variantRequests.map(\.eaters), [[mihai]])
        XCTAssertEqual(eaters, [[ana], [ioana], [mihai]])
        XCTAssertEqual(table.dish(of: mihai)?.variantID, new.id)
        XCTAssertNil(table.dish(of: mihai)?.servings, "Worked out from his portion")
    }

    func testANewRecipeIsForThemAlone() async {
        let pie = FakeRecipeService.recipe("Pie"), model = sheet(for: mihai)
        fakeRecipes.answers = [.success(FakeRecipeService.generated(pie))]
        fakeRecipes.saved.append(pie)
        let saved = await model.write("Pie", changing: nil)
        XCTAssertEqual(saved, .all)
        XCTAssertEqual(fakeRecipes.requests, [RecipeRequest(text: "Pie", servings: 1, away: [ana, ioana], eaters: [mihai])])
        XCTAssertEqual(table.dish(of: mihai)?.variantID, pie.variants[0].id)
    }

    func testWhatBreaksTheirAllergyIsntPlanned() async {
        let model = sheet(for: mihai)
        fakeRecipes.newVariants = [
            .success(NewVariantResult(variant: nil, eaters: [mihai], checks: [FakeRecipeService.nuts(mihai)])),
            .success(NewVariantResult(variant: written(), eaters: [mihai], checks: [])),
        ]
        var saved = await model.write("with nuts", changing: roast.variants[0])
        XCTAssertNil(saved)
        XCTAssertEqual(model.status, .conflict([FakeRecipeService.nuts(mihai)]))
        XCTAssertTrue(fake.choices.isEmpty)
        // The same words once more are another request: the server would give the same answer.
        saved = await model.write("with nuts", changing: roast.variants[0])
        XCTAssertEqual(saved, .all)
        XCTAssertNotEqual(fakeRecipes.calls[0], fakeRecipes.calls[1])
    }

    func testItAsksWhenNobodyIsSure() async {
        let model = sheet(for: mihai)
        fakeRecipes.newVariants = [.success(NewVariantResult(variant: written([MemberCheck(userID: mihai, unchecked: ["kiwi"])]), eaters: [mihai], checks: []))]
        var saved = await model.write("fruit", changing: roast.variants[0])
        XCTAssertNil(saved)
        XCTAssertTrue(fake.choices.isEmpty)
        guard case .asks(let food, let question) = model.status else { return XCTFail("\(model.status)") }
        XCTAssertTrue(question.contains("kiwi (Mihai)"))
        saved = await model.again(food, seen: question)
        XCTAssertEqual(saved, .all)
    }

    func testItAsksBeforeSomeoneGetsADishTheyCantHave() async {
        let model = sheet(for: mihai)
        let saved = await model.give(.dish(own.id))
        XCTAssertNil(saved)
        XCTAssertTrue(fake.choices.isEmpty)
        guard case .asks = model.status else { return XCTFail("\(model.status)") }
        // Nor one whose recipe isn't here, or was deleted.
        XCTAssertNotNil(model.question(.recipe(UUID())))
        XCTAssertNil(model.question(.dish(shared.id)))
        give(nil, to: 0)
        await plan.load()
        XCTAssertNotNil(model.question(.dish(shared.id)))
        XCTAssertNil(model.question(.nothing))
    }

    func testALostAnswerIsAskedForAgainAndNothingIsWrittenTwice() async {
        let model = sheet(for: mihai), new = written()
        fakeRecipes.newVariants = [.failure(AIFailure.interrupted), .success(NewVariantResult(variant: new, eaters: [mihai], checks: []))]
        var saved = await model.write("fish", changing: roast.variants[0])
        XCTAssertNil(saved)
        XCTAssertEqual(model.status, .failed(.interrupted))
        saved = await model.write("fish", changing: roast.variants[0])
        XCTAssertEqual(saved, .all)
        XCTAssertEqual(fakeRecipes.calls[0], fakeRecipes.calls[1])
        XCTAssertTrue(fakeRecipes.stopped.isEmpty)
    }

    func testStopPlansNothing() async {
        let model = sheet(for: mihai)
        fakeRecipes.newVariants = [.success(NewVariantResult(variant: written(), eaters: [mihai], checks: []))]
        fakeRecipes.whileWaiting = { try await Task.sleep(for: .seconds(5)) }
        async let result = model.write("fish", changing: roast.variants[0])
        await until { !self.fakeRecipes.calls.isEmpty }
        fakeRecipes.whileWaiting = nil
        model.stop()
        let saved = await result
        XCTAssertNil(saved)
        XCTAssertEqual(model.status, .idle)
        await until { self.fakeRecipes.stopped == self.fakeRecipes.calls }
        XCTAssertTrue(fake.choices.isEmpty)
    }

    func testAMealChangedWhileItWasWrittenStays() async {
        let model = sheet(for: mihai), new = written()
        fakeRecipes.newVariants = [.success(NewVariantResult(variant: new, eaters: [mihai], checks: []))]
        fakeRecipes.whileWaiting = { @MainActor [self] in
            guard fake.saved.count == 2 else { return }
            fake.saved = [PlannedMeal(id: UUID(), place: dinner, variantID: soup.variants[0].id, servings: 3)]
            await plan.load()
        }
        let saved = await model.write("fish", changing: roast.variants[0])
        XCTAssertEqual(saved, .notAll)
        XCTAssertEqual(plan.dishes(at: dinner).map(\.variantID), [soup.variants[0].id])
        XCTAssertNotNil(recipes.variant(new.id), "It is in the recipes")
        XCTAssertEqual(outcomes.last?.result.kept, [dinner])
    }

    func testAChangeThatIsntSavedCanBeTriedAgain() async {
        let model = sheet(for: ioana)
        fake.saveError = URLError(.timedOut)
        var saved = await model.give(.dish(shared.id))
        XCTAssertNil(saved)
        XCTAssertEqual(model.status, .unsaved(.dish(shared.id)))
        fake.saveError = nil
        saved = await model.again(.dish(shared.id))
        XCTAssertEqual(saved, .all)
        XCTAssertEqual(plan.dishes(at: dinner).count, 1)
    }

    /// Saved, but the answer got lost. "Try again" finds it there, and nobody else is to blame. The plan may have been read
    /// again before the tap.
    func testTryingAgainAfterALostAnswerSaysNothing() async {
        await setChecks([], on: chickpeas)
        let foods: [(UUID, () -> MealTable.Food)] = [
            (mihai, { .dish(self.own.id) }), (mihai, { .recipe(self.soup.variants[0].id) }), (mihai, { .nothing }), (ioana, { .dish(self.shared.id) }),
        ]
        let start = fake.saved
        for (index, (person, food)) in foods.enumerated() {
            for isRead in [false, true] {
                fake.saved = start
                await plan.load()
                let model = sheet(for: person), food = food()
                fake.losesAnswer = true
                var saved = await model.give(food)
                if case .asks = model.status { saved = await model.again(food, seen: model.question(food)) }
                XCTAssertNil(saved)
                XCTAssertEqual(model.status, .unsaved(food))
                if isRead { await plan.load() }
                saved = await model.again(food)
                XCTAssertEqual(saved, .all, "\(index), read: \(isRead)")
                XCTAssertTrue(outcomes.isEmpty, "\(index), read: \(isRead)")
            }
        }
        // What someone else did is said still.
        fake.saved = start
        await plan.load()
        let model = sheet(for: mihai)
        fake.losesAnswer = true
        _ = await model.give(.recipe(soup.variants[0].id))
        fake.saved = [PlannedMeal(id: UUID(), place: dinner, variantID: roast.variants[0].id, servings: 3)]
        let saved = await model.again(.recipe(soup.variants[0].id))
        XCTAssertEqual(saved, .notAll)
        XCTAssertEqual(outcomes.map(\.result.kept), [[dinner]])
    }

    /// The same from a recipe's page, which sends a whole meal.
    func testAMealThatIsThereAlreadyIsntSomeoneElses() async {
        let old = plan.dishes(at: dinner).map(\.id)
        func choice(_ servings: Int = 3, _ away: Set<UUID> = []) -> MealChoice {
            MealChoice(slot: MealSlot(dinner, replaces: old, leftOut: away), variantID: soup.variants[0].id, servings: servings)
        }
        fake.losesAnswer = true
        var saved = await plan.set([choice()])
        XCTAssertEqual(saved, .failed)
        saved = await plan.set([choice()])
        XCTAssertEqual(saved, .all)
        XCTAssertTrue(outcomes.isEmpty)
        for other in [choice(2), choice(3, [mihai])] {
            saved = await plan.set([other])
            XCTAssertEqual(saved, .notAll)
        }
        XCTAssertEqual(outcomes.count, 2)
    }
}

/// SplitMix64
struct Seeded: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
