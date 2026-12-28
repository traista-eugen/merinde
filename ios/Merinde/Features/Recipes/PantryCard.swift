import SwiftUI

/// Shown on a recipe when something is missing or not enough, with the ways forward
/// ([Recipe](../../../../docs/design/recipes.md#recipe-pushed)).
struct PantryCard: View {
    @Environment(ShoppingListModel.self) private var shoppingList
    @Environment(Connectivity.self) private var connectivity

    /// For the servings on screen.
    let ingredients: [Ingredient]
    let stock: RecipeStock
    let onWithout: ([String]) -> Void
    let onAdd: ([NeededFood]) -> Void

    private var short: [(ingredient: Ingredient, stock: IngredientStock)] {
        zip(ingredients, stock.ingredients).filter { $0.1.isShort }.map { ($0, $1) }
    }

    private var toBuy: [NeededFood] {
        short.filter { !shoppingList.contains($0.ingredient.name, productID: $0.ingredient.productID) }.map { ingredient, stock in
            var food = NeededFood(name: ingredient.name, productID: ingredient.productID)
            if case .quantity(let value, let unit) = stock.lacking { (food.quantity, food.unit) = (value, unit) }
            return food
        }
    }

    var body: some View {
        let names = short.map(\.ingredient.name).uniqued()
        let color = stock.missing > 0 ? Color.beet : .saffron
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Label(RecipeStockText.summary(stock), systemImage: stock.missing > 0 ? "circle.dashed" : "circle.lefthalf.filled")
                    .font(.headline)
                    .foregroundStyle(color)
                Text(names.formatted(.list(type: .and)))
            }
            .font(.subheadline)
            .foregroundStyle(Color.ink)
            .accessibilityElement(children: .combine)

            FlowLayout {
                Button("Variant without them") { onWithout(names) }
                    .buttonStyle(.bordered)
                    .disabled(!connectivity.isOnline)
                if toBuy.isEmpty {
                    Label("On the list", systemImage: "checkmark")
                        .foregroundStyle(Color.herb)
                        .padding(.vertical, 7)
                } else {
                    Button("Add to list") { onAdd(toBuy) }
                        .buttonStyle(.borderedProminent)
                        .disabled(!connectivity.isOnline)
                }
            }
            .buttonBorderShape(.roundedRectangle(radius: 17))
            .font(.subheadline.weight(.semibold))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// What is missing for a recipe, the worst of it.
struct StockPill: View {
    let stock: RecipeStock

    var body: some View {
        if stock.missing > 0 {
            Pill(text: String(localized: "\(stock.missing) missing"), color: .beet)
        } else if stock.notEnough > 0 {
            Pill(text: String(localized: "\(stock.notEnough) not enough"), color: .saffron)
        } else {
            Pill(text: String(localized: "Have all"), color: .herb)
        }
    }
}

enum RecipeStockText {
    /// "1 missing, 2 not enough"; empty when nothing is short.
    static func summary(_ stock: RecipeStock) -> String {
        [
            stock.missing > 0 ? String(localized: "\(stock.missing) missing") : nil,
            stock.notEnough > 0 ? String(localized: "\(stock.notEnough) not enough") : nil,
        ].compactMap { $0 }.joined(separator: ", ")
    }

    /// Under the ingredient's name.
    static func note(_ stock: IngredientStock) -> String? {
        switch stock.state {
        case .missing: String(localized: "Missing")
        case .low: String(localized: "Running low")
        case .have, .notEnough: stock.available.map { String(localized: "You have \($0.text)") }
        case .untracked: nil
        }
    }
}

extension IngredientStock.State {
    var symbol: String? {
        switch self {
        case .have: "checkmark.circle.fill"
        case .low, .notEnough: "circle.lefthalf.filled"
        case .missing: "circle.dashed"
        case .untracked: nil
        }
    }

    var color: Color {
        switch self {
        case .have: .herb
        case .low, .notEnough: .saffron
        case .missing: .beet
        case .untracked: .inkSecondary
        }
    }

    var spoken: String? {
        switch self {
        case .have: String(localized: "Have")
        case .low: nil
        case .notEnough: String(localized: "Not enough")
        case .missing: nil
        case .untracked: nil
        }
    }
}
