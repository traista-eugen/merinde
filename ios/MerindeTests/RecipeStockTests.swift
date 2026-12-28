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
        RecipeStock(ingredients, in: PantryIndex(pantry)).ingredients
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
        servings: 4)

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

    func testTheSameAgainIsOneBatchAndSomethingElseTakesTheLostOneBack() async throws {
        let household = UUID()
        fake.changeError = URLError(.timedOut)
        let failed = await model.save(changes(), in: pantry, household: household)
        XCTAssertNil(failed)
        XCTAssertTrue(model.didFail)
        fake.changeError = nil
        let first = await model.save(changes(), in: pantry, household: household)
        XCTAssertEqual(first?.count, 2)
        XCTAssertTrue(fake.undone.isEmpty)
        model.skipped = [0]
        let second = await model.save(changes(), in: pantry, household: household)
        XCTAssertEqual(fake.undone, [first?.batch].compactMap { $0 })
        XCTAssertNotEqual(second?.batch, first?.batch)
    }
}
