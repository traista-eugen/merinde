import XCTest
@testable import Merinde

final class RecipeStockTests: XCTestCase {
    private func need(_ name: String, _ quantity: Double?, _ unit: String?, product: UUID? = nil) -> Ingredient {
        Ingredient(name: name, quantity: quantity, unit: unit, allergens: [], productID: product)
    }

    private func has(_ name: String, _ amount: PantryAmount, product: UUID? = nil, _ day: String? = nil) -> PantryItem {
        PantryItem(id: UUID(), productID: product, name: name, amount: amount, expiresOn: day.flatMap(Day.init), isEstimated: false)
    }

    private func stock(_ ingredients: [Ingredient], _ pantry: [PantryItem]) -> [IngredientStock] {
        RecipeStock(ingredients, in: PantryIndex(pantry, today: Day("2026-10-28")!)).ingredients
    }

    func testHaveNotEnoughAndMissing() {
        let result = RecipeStock(
            [need("lapte", 200, "ml"), need("smântână", 0.5, "l"), need("Făină", 300, "g")],
            in: PantryIndex([has("Lapte", .quantity(1, .l)), has("Smantana", .quantity(100, .ml))]))
        XCTAssertEqual(result.ingredients.map(\.state), [.have, .notEnough, .missing])
        XCTAssertEqual(result.missing, 1)
        XCTAssertEqual(result.notEnough, 1)
        XCTAssertEqual(result.ingredients[1].available, .quantity(100, .ml))
        XCTAssertEqual(result.ingredients[1].lacking, .quantity(0.4, .l))
        XCTAssertEqual(result.ingredients[2].lacking, .quantity(300, .g))
        XCTAssertEqual(result.ingredients[0].uses.first?.left, .quantity(0.8, .l))
    }

    func testTheProductCountsMoreThanTheName() {
        let product = UUID()
        XCTAssertEqual(stock([need("cașcaval", 100, "g", product: product)], [has("Brânză maturată", .quantity(200, .g), product: product)])[0].state, .have)
    }

    func testPluralsAndDiacriticsAreTheSameFood() {
        XCTAssertEqual(stock([need("ouă", 3, "pc")], [has("Ou", .quantity(6, .pc))])[0].state, .have)
        XCTAssertEqual(stock([need("egg", 1, "pc")], [has("Eggs", .quantity(6, .pc))])[0].state, .have)
        XCTAssertEqual(stock([need("roșii", 2, nil)], [has("Rosie", .quantity(6, .pc))])[0].state, .have)
    }

    func testMilkIsNotCoconutMilk() {
        XCTAssertEqual(stock([need("milk", 100, "ml")], [has("Coconut milk", .quantity(400, .ml))])[0].state, .missing)
    }

    func testStaplesAreLooserAndNeverUsedUp() {
        let oil = stock([need("oil", 2, "tbsp")], [has("Sunflower oil", .level(.low))])[0]
        XCTAssertEqual(oil.state, .low)
        XCTAssertTrue(oil.isRough)
        XCTAssertTrue(oil.uses.isEmpty)
        XCTAssertEqual(stock([need("oil", 2, "tbsp")], [has("Sunflower oil", .level(.out))])[0].state, .missing)
        XCTAssertNil(stock([need("oil", 2, "tbsp")], [])[0].lacking)
    }

    func testToTasteAndWaterAreNotMissing() {
        XCTAssertEqual(stock([need("sare", nil, nil), need("apă", 1, "l")], []).map(\.state), [.untracked, .untracked])
        XCTAssertEqual(stock([need("sare", nil, nil)], [has("Sare", .level(.out))])[0].state, .missing)
        XCTAssertEqual(stock([need("sare", nil, nil)], [has("Sare", .level(.have))])[0].state, .have)
    }

    func testUsesWhatGoesBadFirst() {
        let old = has("Spanac", .quantity(200, .g), "2026-10-30"), new = has("Spanac", .quantity(0.5, .kg), "2026-11-09")
        let result = stock([need("spanac", 400, "g")], [new, old])[0]
        XCTAssertEqual(result.state, .have)
        XCTAssertEqual(result.uses, [
            .init(item: old.id, amount: .quantity(200, .g), left: .quantity(0, .g)),
            .init(item: new.id, amount: .quantity(0.2, .kg), left: .quantity(0.3, .kg)),
        ])
        XCTAssertEqual(result.expiresOn, old.expiresOn)
    }

    func testASpoonFromAFullBagIsEnough() {
        for (food, quantity, unit) in [("sugar", 1, "tsp"), ("făină", 0.5, "tsp"), ("sare", 1, "pinch"), ("zahăr", 1, "pinch")] as [(String, Double, String)] {
            XCTAssertEqual(stock([need(food, quantity, unit)], [has(food, .quantity(1, .kg))])[0].state, .have, food)
        }
        let oil = stock([need("ulei", 0.25, "tsp")], [has("Ulei", .quantity(1, .l))])[0]
        XCTAssertEqual(oil.state, .have)
        XCTAssertEqual(oil.uses.first?.shown.amount, .quantity(1, .ml))
        XCTAssertEqual(oil.uses.first?.shown.left, .quantity(999, .ml), "Not −0 l → 1 l")
        XCTAssertEqual(stock([need("sugar", 200, "g")], [has("Sugar", .quantity(0.1, .kg))])[0].state, .notEnough)
    }

    func testPieceWeightsAreOnlyForTheFoodItself() {
        for food in ["roșii la conservă", "varză roșie", "linte roșie", "cherry tomatoes", "ardei iute", "black pepper", "red pepper flakes", "canned tomatoes", "sweet potato"] {
            XCTAssertNil(KitchenMeasure.convert(1, "pc", of: food, to: .g), food)
        }
        for (food, grams) in [("roșii", 120), ("roșii mari", 120), ("tomate", 120), ("mere roșii", 180), ("măr roșu", 180), ("large eggs", 55), ("ceapă roșie", 110), ("Ardei roșu", 150), ("ardei gras", 150), ("ardei grași roșii", 150), ("ardei capia", 150), ("red peppers", 150), ("lime", 70), ("lămâie verde", 70), ("lămâi", 100), ("green onions", 15)] as [(String, Double)] {
            XCTAssertEqual(KitchenMeasure.convert(1, "pc", of: food, to: .g), grams, food)
        }
    }

    func testIrregularPlurals() {
        for (one, many) in [
            ("ceapă", "cepe"), ("măr", "mere"), ("pară", "pere"), ("lămâie", "lămâi"), ("vânătă", "vinete"), ("dovlecel", "dovlecei"),
            ("strawberry", "strawberries"), ("cherry", "cherries"), ("bay leaf", "bay leaves"), ("cookie", "cookies"),
        ] { XCTAssertEqual(FoodName.words(one), FoodName.words(many), many) }
        XCTAssertNotEqual(FoodName.words("dovleci"), FoodName.words("dovlecei"), "Pumpkins and courgettes")
    }

    func testFoodsThatDifferOnlyInTheirEnding() {
        for (one, other) in [
            ("pesto", "pește"), ("orz", "orzo"), ("cocos", "cocoa"), ("cocos", "coca"), ("rosé", "roșii"), ("rosé", "roșie"), ("mac", "maca"), ("macaroni", "macarons"), ("paste", "păstăi"),
            ("mare", "mere"), ("mari", "măr"), ("griș", "grâu"), ("mac", "mace"), ("ham", "hamei"),
        ] { XCTAssertNotEqual(FoodName.words(one), FoodName.words(other), "\(one), \(other)") }
        for (one, many) in [
            ("tomato", "tomatoes"), ("potato", "potatoes"), ("mango", "mangoes"), ("avocado", "avocados"), ("păstaie", "păstăi"),
            ("macaroni", "macaroane"), ("mare", "mari"), ("tomato", "tomate"),
        ] { XCTAssertEqual(FoodName.words(one), FoodName.words(many), many) }
        let pesto = has("Pesto", .quantity(190, .g))
        let fish = stock([need("pește", 150, "g")], [pesto])[0]
        XCTAssertEqual(fish.state, .missing)
        XCTAssertTrue(fish.uses.isEmpty)
        XCTAssertEqual(RecipeStock([need("pește", 150, "g")], in: PantryIndex([pesto])).needs(of: [need("pește", 150, "g")]).map(\.name), ["pește"])
    }

    func testAnotherRoughFoodIsStillAnotherFood() {
        for (needed, there) in [("unt", "Unt de arahide"), ("milk", "Coconut milk"), ("sugar", "Vanilla sugar"), ("făină", "Făină de porumb")] {
            XCTAssertEqual(stock([need(needed, 100, "g")], [has(there, .level(.have))])[0].state, .missing, there)
        }
        XCTAssertEqual(stock([need("zahăr", 100, "g")], [has("Zahăr tos", .level(.have))])[0].state, .have)
    }

    func testExpiredFoodIsUsedLastAndSaidSo() {
        let old = has("Iaurt", .quantity(200, .g), "2026-10-22"), new = has("Iaurt", .quantity(500, .g), "2026-11-05")
        let fresh = stock([need("iaurt", 200, "g")], [old, new])[0]
        XCTAssertEqual(fresh.uses.map(\.item), [new.id])
        XCTAssertFalse(fresh.countsExpired)
        XCTAssertTrue(stock([need("iaurt", 600, "g")], [old, new])[0].countsExpired)
        let only = stock([need("iaurt", 200, "g")], [old])[0]
        XCTAssertEqual(only.state, .have)
        XCTAssertTrue(only.countsExpired)
    }

    func testNotOneTooMany() {
        for needed in 1...30 {
            for there in 0..<needed where there > 0 {
                let result = stock([need("ouă", Double(needed), "pc")], [has("Ouă", .quantity(Double(there), .pc))])[0]
                XCTAssertEqual(result.lacking, .quantity(Double(needed - there), .pc), "\(needed) − \(there)")
            }
        }
        XCTAssertEqual(stock([need("unt", 500, "g")], [has("Unt", .quantity(350, .g))])[0].lacking, .quantity(150, .g))
    }

    func testAFoodListedTwiceIsBoughtOnceWithBothAmounts() {
        let ingredients = [need("ouă", 4, "pc"), need("lapte", 500, "ml"), need("ou", 3, nil)]
        let needs = RecipeStock(ingredients, in: PantryIndex([])).needs(of: ingredients)
        XCTAssertEqual(needs, [NeededFood(name: "ouă", quantity: 7, unit: .pc), NeededFood(name: "lapte", quantity: 500, unit: .ml)])
    }

    func testTwoIngredientsShareOneFood() {
        let result = stock([need("ouă", 4, "pc"), need("ou", 3, "pc")], [has("Ouă", .quantity(6, .pc))])
        XCTAssertEqual(result.map(\.state), [.have, .notEnough])
        XCTAssertEqual(result[1].available, .quantity(2, .pc))
        XCTAssertEqual(result[1].lacking, .quantity(1, .pc))
    }

    func testUnitsNobodyCanCompare() {
        let result = stock([need("fasole", 1, "pc")], [has("Fasole", .quantity(400, .g))])[0]
        XCTAssertEqual(result.state, .have)
        XCTAssertEqual(result.available, .quantity(400, .g))
        XCTAssertTrue(result.uses.isEmpty)
    }

    func testMeasures() throws {
        func convert(_ quantity: Double, _ unit: String?, _ food: String, _ target: PantryUnit) throws -> Double {
            try XCTUnwrap(KitchenMeasure.convert(quantity, unit, of: food, to: target))
        }
        XCTAssertEqual(try convert(1, "clove", "usturoi", .g), 5)
        XCTAssertEqual(try convert(2, "clove", "Garlic", .pc), 0.2, accuracy: 0.001)
        XCTAssertEqual(try convert(1.5, "kg", "făină", .g), 1500)
        XCTAssertEqual(try convert(2, "tbsp", "ulei", .ml), 30)
        XCTAssertEqual(try convert(1, "cup", "flour", .g), 132.5, accuracy: 0.001)
        XCTAssertEqual(try convert(3, "pc", "cepe", .kg), 0.33, accuracy: 0.001)
        XCTAssertEqual(try convert(220, "g", "ceapă", .pc), 2, accuracy: 0.001)
        XCTAssertEqual(try convert(500, "g", "lapte", .l), 0.5, accuracy: 0.001)
        XCTAssertEqual(try convert(1, "bunch", "mărar", .pc), 1)
        XCTAssertEqual(try convert(2, nil, "ouă", .pc), 2)
        XCTAssertNil(KitchenMeasure.convert(1, "pc", of: "conservă de ton", to: .g))
        XCTAssertNil(KitchenMeasure.convert(1, "pc", of: "pastă de roșii", to: .g))
        XCTAssertNil(KitchenMeasure.convert(1, "tbsp", of: "ceva", to: .pc))
    }
}

@MainActor
final class CookedModelTests: XCTestCase {
    private let spinach = PantryItem(id: UUID(), name: "Spanac", amount: .quantity(500, .g), expiresOn: nil, isEstimated: false)
    private let eggs = PantryItem(id: UUID(), name: "Ouă", amount: .quantity(6, .pc), expiresOn: nil, isEstimated: false)
    private let salt = PantryItem(id: UUID(), name: "Sare", amount: .level(.have), expiresOn: nil, isEstimated: false)
    private let fake = FakePantryService()
    private lazy var pantry = PantryModel(service: fake)
    private lazy var model = CookedModel(
        RecipeContent(
            servings: 4, totalMinutes: 30,
            ingredients: [
                Ingredient(name: "spanac", quantity: 300, unit: "g", allergens: [], productID: nil),
                Ingredient(name: "ouă", quantity: 2, unit: "pc", allergens: [], productID: nil),
                Ingredient(name: "ou", quantity: 1, unit: "pc", allergens: [], productID: nil),
                Ingredient(name: "sare", quantity: 5, unit: "g", allergens: [], productID: nil),
            ], steps: []),
        servings: 4, for: .recipe(on: Day()))

    private func changes() -> [PantryChange] { CookedModel.changes(model.stock(in: [spinach, eggs, salt])) }

    func testSubtractsForTheServingsOncePerFoodAndNotFromStaples() {
        XCTAssertEqual(changes(), [.cook(spinach.id, .quantity(300, .g)), .cook(eggs.id, .quantity(3, .pc))])
        model.servings = 8
        XCTAssertEqual(changes(), [.cook(spinach.id, .quantity(500, .g)), .cook(eggs.id, .quantity(6, .pc))])
        XCTAssertEqual(model.stock(in: [spinach]).ingredients[0].uses.first?.left.isOut, true)
    }

    func testASkippedIngredientStays() {
        model.skipped = [0, 1]
        XCTAssertEqual(changes(), [.cook(eggs.id, .quantity(1, .pc))])
    }

    private let variant = UUID()
    private let planned = FakePlanService()
    private lazy var plan = PlanModel(service: planned)

    private func save() async -> CookedModel.Outcome? { await model.save(variant, in: pantry, plan: plan) }

    private func stocked() async {
        fake.saved = [spinach, eggs, salt]
        await pantry.load()
    }

    /// The answer got lost, and the app read the pantry again before the next try.
    func testTryingAgainSendsTheSameAlthoughThePantryShowsItAlready() async {
        await stocked()
        (fake.changeError, fake.losesAnswers) = (URLError(.networkConnectionLost), true)
        let failed = await save()
        XCTAssertNil(failed)
        XCTAssertTrue(model.didFail)
        await pantry.load()
        XCTAssertEqual(pantry.item(spinach.id)?.amount, .quantity(200, .g))
        XCTAssertEqual(model.stock(in: pantry.items).ingredients[0].uses.first?.amount, .quantity(300, .g), "The sheet says the same")
        fake.changeError = nil
        let saved = await save()
        XCTAssertEqual(saved?.batch, fake.batches[0])
        XCTAssertEqual(fake.batches[0], fake.batches[1])
        XCTAssertEqual(fake.changes[0], fake.changes[1])
        XCTAssertTrue(fake.undone.isEmpty)
        XCTAssertEqual(pantry.item(spinach.id)?.amount, .quantity(200, .g))
        XCTAssertNil(model.abandon())
    }

    func testSomethingElseTakesTheLostOneBackAndCountsAgain() async {
        await stocked()
        (fake.changeError, fake.losesAnswers) = (URLError(.networkConnectionLost), true)
        _ = await save()
        await pantry.load()
        fake.changeError = nil
        model.servings = 8
        let saved = await save()
        XCTAssertEqual(fake.undone, [fake.batches[0]])
        XCTAssertNotEqual(fake.batches[0], fake.batches[1])
        XCTAssertEqual(saved?.count, 2)
        XCTAssertEqual(fake.changes[1], [.cook(spinach.id, .quantity(500, .g)), .cook(eggs.id, .quantity(6, .pc))])
    }

    func testCancelTakesBackOnlyWhatMayHaveBeenSaved() async {
        await stocked()
        fake.changeError = URLError(.notConnectedToInternet)
        _ = await save()
        XCTAssertNil(model.abandon(), "Never sent")
        fake.changeError = URLError(.timedOut)
        _ = await save()
        XCTAssertEqual(model.abandon()?.batch, fake.batches[1])
    }

    private func planDinner() async {
        planned.saved = [PlannedMeal(id: UUID(), place: MealPlace(day: Day(), meal: .dinner), variantID: variant, servings: 2)]
        await plan.load()
    }

    func testAMarkThatIsntSavedIsNoSuccess() async {
        await planDinner()
        planned.cookedError = URLError(.timedOut)
        let failed = await save()
        XCTAssertNil(failed, "The sheet stays")
        XCTAssertTrue(model.didFail)
        XCTAssertFalse(plan.meals[0].isCooked)
        planned.cookedError = nil
        let saved = await save()
        XCTAssertEqual(saved, CookedModel.Outcome(planned: planned.saved[0].id))
        XCTAssertNil(model.abandon())
    }

    /// The answer got lost, and the app read the plan again before the next try: the next meal isn't cooked.
    func testTryingAgainMarksTheSameMeal() async {
        await planDinner()
        let next = PlannedMeal(id: UUID(), place: MealPlace(day: Day().adding(days: 1), meal: .dinner), variantID: variant, servings: 2)
        planned.saved.append(next)
        planned.cookedError = URLError(.timedOut)
        _ = await save()
        planned.cookedError = nil
        planned.saved[0].isCooked = true
        await plan.load()
        let saved = await save()
        XCTAssertEqual(saved?.planned, planned.saved[0].id)
        XCTAssertEqual(planned.saved.map(\.isCooked), [true, false])
    }

    /// The mark was saved and only its answer got lost, so the plan shows the meal as cooked.
    func testAMarkThatWasSavedAfterAllCanBeSentAgain() async {
        await planDinner()
        XCTAssertTrue(model.marksMeal(variant, in: plan))
        planned.cookedError = URLError(.timedOut)
        _ = await save()
        planned.cookedError = nil
        planned.saved[0].isCooked = true
        await plan.load()
        XCTAssertTrue(model.marksMeal(variant, in: plan), "The sheet says to try again")
        let saved = await save()
        XCTAssertEqual(saved, CookedModel.Outcome(planned: planned.saved[0].id))
        XCTAssertFalse(model.marksMeal(variant, in: plan))
    }

    func testCancelTakesBackAMarkThatMayHaveBeenSaved() async {
        await planDinner()
        planned.cookedError = URLError(.notConnectedToInternet)
        _ = await save()
        XCTAssertNil(model.abandon(), "Never sent")
        planned.cookedError = URLError(.timedOut)
        _ = await save()
        XCTAssertEqual(model.abandon(), CookedModel.Outcome(planned: planned.saved[0].id))
    }

    func testAMealThatIsGoneFromThePlanIsntMarkedForEver() async {
        await planDinner()
        planned.saved = []
        let saved = await save()
        XCTAssertEqual(saved, CookedModel.Outcome(), "Nothing to mark any more")
        XCTAssertEqual(plan.meals, [], "The plan was read again")
    }

    /// The server says it is gone, and lists it all the same.
    func testAMealThatIsRefusedIsntSentAgainAndAgain() async {
        await planDinner()
        planned.refusals = 1
        let saved = await save()
        XCTAssertEqual(saved, CookedModel.Outcome())
        XCTAssertFalse(planned.saved[0].isCooked)
    }

    func testNobodyCanSayWhatBecameOfTheMeal() async {
        await stocked()
        await planDinner()
        planned.saved = []
        planned.loadError = URLError(.timedOut)
        let saved = await save()
        XCTAssertEqual(saved?.count, 2)
        XCTAssertEqual(saved?.isUnmarked, true, "It may be there under another id")
        XCTAssertNil(saved?.planned, "Nothing for Undo")
    }

    func testWhatIsSubtractedStaysAlthoughTheMealIsntMarked() async {
        await stocked()
        await planDinner()
        planned.cookedError = URLError(.timedOut)
        let saved = await save()
        XCTAssertEqual(saved?.batch, fake.batches[0])
        XCTAssertEqual(saved?.count, 2)
        XCTAssertEqual(saved?.isUnmarked, true)
        XCTAssertFalse(model.didFail)
        XCTAssertNil(model.abandon(), "Undo is in the message")
    }

    func testUndoGoesOnUntilTheMarkIsGoneToo() async {
        await stocked()
        await planDinner()
        let saved = await save()
        planned.cookedError = URLError(.timedOut)
        let left = await saved?.undone(in: pantry, plan)
        XCTAssertEqual(fake.undone, fake.batches)
        XCTAssertNil(left?.batch)
        XCTAssertEqual(left?.planned, planned.saved[0].id)
        XCTAssertTrue(plan.meals[0].isCooked, "It still is")
        planned.cookedError = nil
        let nothing = await left?.undone(in: pantry, plan)
        XCTAssertNil(nothing)
        XCTAssertEqual(fake.undone.count, 1)
        XCTAssertFalse(planned.saved[0].isCooked)
    }

    func testAPlannedMealIsCookedAlsoWithoutAnythingToSubtract() async {
        planned.saved = [PlannedMeal(id: UUID(), place: MealPlace(day: Day(), meal: .dinner), variantID: variant, servings: 2)]
        await plan.load()
        let saved = await save()
        XCTAssertEqual(saved, CookedModel.Outcome(planned: planned.saved[0].id))
        XCTAssertTrue(planned.saved[0].isCooked)
        XCTAssertTrue(fake.batches.isEmpty)
        planned.saved[0].isCooked = false
        await plan.load()
        let again = await save()
        XCTAssertNil(again)
        XCTAssertFalse(planned.saved[0].isCooked, "Saved once, for good")
    }
}
