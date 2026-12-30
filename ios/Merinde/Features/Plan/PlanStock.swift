import Foundation

/// A planned meal with what is known about it.
struct PlannedDish: Identifiable {
    let meal: PlannedMeal
    /// Nil when the recipe was deleted, or couldn't be loaded.
    let recipe: Recipe?
    let variant: RecipeVariant?
    /// For the servings of this meal.
    let content: RecipeContent?
    /// Nil until the pantry is loaded, and for a meal that is cooked or over.
    let stock: RecipeStock?
    /// The names of the pantry items it uses.
    var items: Set<String> = []
    /// Ingredients it uses that would go bad within the week.
    let expiring: [String]
    /// Ingredients that are there, but by an estimate no longer good on the day.
    let mayGoOff: [String]

    var id: PlannedMeal.ID { meal.id }
}

/// The plan against the pantry: each meal counts on what the ones before it leave.
struct PlanStock {
    let dishes: [PlannedDish]
    /// How many pantry items expire within the week, and how many of them the plan uses.
    let expiring: Int
    let used: Int
    /// What the whole plan still takes, each food once with its amounts added up.
    let needs: [NeededFood]
    /// The days those are for.
    let daysToCook: Int

    private static let week = 7

    /// `meals` in the order they are eaten; `pantry` is nil until it is loaded.
    init(_ meals: [PlannedMeal], recipes: [Recipe], pantry: [PantryItem]?, now: Date = Date()) {
        let today = Day(now)
        var found: [RecipeVariant.ID: (Recipe, RecipeVariant)] = [:]
        for recipe in recipes { for variant in recipe.variants { found[variant.id] = (recipe, variant) } }
        let soon = (pantry ?? []).reduce(into: [PantryItem.ID: Day]()) { soon, item in
            guard !item.amount.isOut, let day = item.expiresOn, (0...Self.week).contains(day.days(since: today)) else { return }
            soon[item.id] = day
        }

        var left: [PantryItem.ID: PantryAmount] = [:]
        var used: Set<PantryItem.ID> = []
        var indexes: [Day: PantryIndex] = [:]
        var short: [PlanNeed] = []
        var days: Set<Day> = []
        let itemNames = Dictionary(uniqueKeysWithValues: (pantry ?? []).map { ($0.id, $0.name) })
        dishes = meals.map { meal in
            let known = meal.variantID.flatMap { found[$0] }
            let content = known.map { $0.1.current.content.scaled(to: meal.servings ?? $0.1.current.content.servings) }
            var stock: RecipeStock?
            var names: [String] = [], mayGoOff: [String] = [], items: Set<String> = []
            let day = meal.place.day
            // Eaten or not, lunch needs nothing any more in the evening.
            let isOver = day < today || (day == today && meal.place.meal.isOver(at: now))
            if !meal.isCooked, !isOver { days.insert(day) }
            if let pantry, let content, !meal.isCooked, !isOver {
                // What will be off by then has to be bought. An estimate isn't that sure: food bought today for
                // Friday would be missing again at once.
                let index = indexes[day] ?? PantryIndex(
                    pantry.filter { item in item.expiresOn.map { $0 >= day || (item.isEstimated && $0 >= today) } ?? true }, today: day)
                indexes[day] = index
                let result = RecipeStock(content.ingredients, in: index, left: &left)
                for (ingredient, one) in zip(content.ingredients, result.ingredients) {
                    let taken = Set(one.uses.map(\.item) + [one.item].compactMap { $0 })
                    let expiring = taken.filter { soon[$0].map { $0 >= day } ?? false }
                    if !expiring.isEmpty { names.append(ingredient.name) }
                    if one.countsExpired { mayGoOff.append(ingredient.name) }
                    items.formUnion(taken.compactMap { itemNames[$0] })
                    used.formUnion(expiring)
                    if one.isShort { short.add(ingredient, lacking: one) }
                }
                stock = result
            }
            return PlannedDish(
                meal: meal, recipe: known?.0, variant: known?.1, content: content, stock: stock, items: items, expiring: names.uniqued(),
                mayGoOff: mayGoOff.uniqued())
        }
        expiring = soon.count
        self.used = used.count
        needs = short.map(\.food)
        daysToCook = days.count
    }

    /// The pantry items among these that no dish uses, other than those of `places`, which are to be planned again.
    func unused(_ foods: [String], besides places: Set<MealPlace>) -> [String] {
        let used = dishes.filter { !places.contains($0.meal.place) }.reduce(into: Set()) { $0.formUnion($1.items) }
        return foods.filter { !used.contains($0) }
    }
}

extension RecipeStock {
    /// What to buy, each food once, also when the recipe lists it twice.
    func needs(of ingredients: [Ingredient]) -> [NeededFood] {
        var short: [PlanNeed] = []
        for (ingredient, stock) in zip(ingredients, self.ingredients) where stock.isShort { short.add(ingredient, lacking: stock) }
        return short.map(\.food)
    }
}

/// One food the plan is short of.
private struct PlanNeed {
    let name: String
    var productID: UUID?
    let words: [String]
    var amounts: [(quantity: Double, unit: String?)] = []

    /// Added up first and rounded to what shops sell after, so three half onions are 2 and not 3.
    /// Without an amount ("some") when the amounts can't be compared, or when nobody buys that little.
    var food: NeededFood {
        var food = NeededFood(name: name, productID: productID)
        // The first unit of a shop that the recipes use and all amounts convert to.
        let base: [String: PantryUnit] = ["pc": .pc, "bunch": .pc, "g": .g, "kg": .g, "ml": .ml, "l": .ml]
        let used = Set(amounts.compactMap { base[$0.unit ?? "pc"] })
        let targets: [PantryUnit] = [.pc, .g, .ml]
        for target in targets where used.contains(target) {
            let converted = amounts.compactMap { KitchenMeasure.convert($0.quantity, $0.unit, of: name, to: target) }
            guard converted.count == amounts.count else { continue }
            var (sum, unit) = (converted.reduce(0, +), target)
            if sum >= 1000, let large = [PantryUnit.g: PantryUnit.kg, .ml: .l][unit] { (sum, unit) = (sum / 1000, large) }
            if case .quantity(let value, let unit) = RecipeStock.shoppingAmount(sum, unit.rawValue) { (food.quantity, food.unit) = (value, unit) }
            break
        }
        return food
    }
}

private extension [PlanNeed] {
    mutating func add(_ ingredient: Ingredient, lacking stock: IngredientStock) {
        let words = FoodName.words(ingredient.name)
        let index = firstIndex { ($0.productID != nil && $0.productID == ingredient.productID) || $0.words == words } ?? count
        if index == count { append(PlanNeed(name: ingredient.name, words: words)) }
        self[index].productID = self[index].productID ?? ingredient.productID
        if let quantity = stock.lackingQuantity { self[index].amounts.append((quantity, stock.lackingUnit)) }
    }
}
