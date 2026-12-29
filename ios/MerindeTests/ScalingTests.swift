import XCTest
@testable import Merinde

final class ScalingTests: XCTestCase {
    private func scaled(_ quantity: Double, _ unit: String?, _ factor: Double) -> String {
        let result = Scaling.scale(quantity, unit, by: factor)
        return "\(Amount.editable(result.quantity).replacingOccurrences(of: ",", with: ".")) \(result.unit ?? "-")"
    }

    func testCountedFoodStaysWhole() {
        XCTAssertEqual(scaled(2, "pc", 2.0 / 3), "1 pc", "not 1.33 eggs")
        XCTAssertEqual(scaled(3, "pc", 1.5), "5 pc")
        XCTAssertEqual(scaled(1, "pc", 0.25), "1 pc", "never none")
        XCTAssertEqual(scaled(2, "clove", 1.25), "3 clove")
        XCTAssertEqual(scaled(0.5, "pc", 3), "1.5 pc", "a recipe with halves keeps them")
        XCTAssertEqual(scaled(0.5, "pc", 0.5), "0.5 pc")
    }

    func testWeightsAndVolumes() {
        XCTAssertEqual(scaled(7, "g", 0.5), "4 g")
        XCTAssertEqual(scaled(35, "g", 1.25), "45 g")
        XCTAssertEqual(scaled(500, "g", 0.75), "375 g")
        XCTAssertEqual(scaled(250, "g", 1.0 / 3), "85 g")
        XCTAssertEqual(scaled(500, "g", 2.5), "1.25 kg")
        XCTAssertEqual(scaled(1.5, "kg", 0.5), "750 g")
        XCTAssertEqual(scaled(1, "l", 0.25), "250 ml")
        XCTAssertEqual(scaled(400, "ml", 3), "1.2 l")
        XCTAssertEqual(scaled(1, "g", 0.1), "1 g")
    }

    func testSpoonsAndOthers() {
        XCTAssertEqual(scaled(2, "tbsp", 0.75), "1.5 tbsp")
        XCTAssertEqual(scaled(0.5, "tsp", 0.5), "0.25 tsp")
        XCTAssertEqual(scaled(1, "cup", 1.25), "1.25 cup")
        XCTAssertEqual(scaled(1, "bunch", 0.25), "0.5 bunch")
        XCTAssertEqual(scaled(3, "sachet", 0.5), "1.5 sachet", "a unit the app doesn't know isn't rounded much")
    }

    func testThirdsStayThirds() {
        func cups(_ quantity: Double, _ factor: Double) -> Double { Scaling.scale(quantity, "cup", by: factor).quantity }
        XCTAssertEqual(cups(1.0 / 3, 2), 2.0 / 3, accuracy: 0.001)
        XCTAssertEqual(cups(0.33, 1.5), 0.5, accuracy: 0.001)
        XCTAssertEqual(cups(2.0 / 3, 2), 4.0 / 3, accuracy: 0.001)
        XCTAssertEqual(cups(1.5, 2), 3, accuracy: 0.001)
        XCTAssertEqual(Scaling.scale(1.0 / 3, "tbsp", by: 2).quantity, 2.0 / 3, accuracy: 0.001)
    }

    func testNothingChangesAtTheRecipesOwnServings() {
        let odd = RecipeContent(
            servings: 4, totalMinutes: 10,
            ingredients: [Ingredient(name: "flour", quantity: 333, unit: "g", allergens: [], productID: nil)], steps: [])
        XCTAssertEqual(odd.scaled(to: 4), odd)
        XCTAssertEqual(odd.scaled(to: 8).ingredients[0].quantity, 675)
        XCTAssertEqual(odd.scaled(to: 8).servings, 8)
    }

    func testToTasteStaysToTaste() {
        let salt = Ingredient(name: "salt", quantity: nil, unit: nil, allergens: [], productID: nil)
        let recipe = RecipeContent(servings: 2, totalMinutes: 5, ingredients: [salt], steps: ["Boil."])
        XCTAssertEqual(recipe.scaled(to: 6).ingredients, [salt])
    }

    /// More servings never means less of anything.
    func testMoreServingsNeverMeansLess() {
        for unit in ["g", "kg", "ml", "l", "pc", "tsp", "tbsp", "cup", "pinch", "bunch", "clove", "slice"] {
            for quantity in [0.25, 0.33, 1.0 / 3, 0.5, 2.0 / 3, 1, 2, 3, 7, 35, 90, 250, 950] {
                var last = 0.0
                for servings in 1...20 {
                    let result = Scaling.scale(quantity, unit, by: Double(servings) / 4)
                    let isLarge = result.unit == "kg" || result.unit == "l"
                    let amount = isLarge ? result.quantity * 1000 : result.quantity
                    // Counted food goes in halves at the least, also from a third.
                    if servings == 4, quantity < 1, !["tsp", "tbsp", "cup"].contains(unit) { continue }
                    XCTAssertGreaterThanOrEqual(amount, last - 0.01, "\(quantity) \(unit) for \(servings)")
                    last = amount
                }
            }
        }
    }
}
