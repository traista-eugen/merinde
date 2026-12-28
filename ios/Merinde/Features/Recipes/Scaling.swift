import Foundation

/// Rescales a recipe to another number of servings, to amounts a cook can measure
/// ([Servings](../../../../docs/design/recipes.md#recipe-pushed)).
enum Scaling {
    /// The same quantity in the same unit when nothing changes; grams become kilograms (and back) when that reads better.
    static func scale(_ quantity: Double, _ unit: String?, by factor: Double) -> (quantity: Double, unit: String?) {
        guard factor != 1, quantity > 0 else { return (quantity, unit) }
        let value = quantity * factor
        switch unit {
        case "g": return metric(value, "g", "kg")
        case "kg": return metric(value * 1000, "g", "kg")
        case "ml": return metric(value, "ml", "l")
        case "l": return metric(value * 1000, "ml", "l")
        case "tsp", "tbsp", "cup":
            // Half spoons, but a pinch of something strong halves to a quarter, not back to a half.
            return (value < 0.5 ? 0.25 : round(value, to: 0.5), unit)
        case "bunch":
            return (max(0.5, round(value, to: 0.5)), unit)
        case nil, "pc", "clove", "slice", "pinch":
            // Whole eggs. A recipe that already asks for half a lemon can have halves.
            let isWhole = quantity.rounded() == quantity
            return (isWhole ? max(1, round(value, to: 1)) : max(0.5, round(value, to: 0.5)), unit)
        default:
            return (round(value, to: 0.01), unit)
        }
    }

    private static func metric(_ value: Double, _ small: String, _ large: String) -> (Double, String?) {
        // Finer steps for small amounts, where 5 g is a lot of yeast.
        let step: Double = value < 10 ? 1 : value < 100 ? 5 : value < 1000 ? 25 : 50
        let rounded = max(1, round(value, to: step))
        return rounded >= 1000 ? (rounded / 1000, large) : (rounded, small)
    }

    private static func round(_ value: Double, to step: Double) -> Double { (value / step).rounded() * step }
}

extension RecipeContent {
    /// Always from the recipe as written, so going up and down again changes nothing.
    func scaled(to target: Int) -> RecipeContent {
        guard servings > 0, target != servings else { return self }
        let factor = Double(target) / Double(servings)
        return RecipeContent(
            servings: target, totalMinutes: totalMinutes,
            ingredients: ingredients.map { item in
                guard let quantity = item.quantity else { return item }
                let scaled = Scaling.scale(quantity, item.unit, by: factor)
                return Ingredient(
                    name: item.name, quantity: scaled.quantity, unit: scaled.unit, allergens: item.allergens, productID: item.productID)
            },
            steps: steps)
    }
}
