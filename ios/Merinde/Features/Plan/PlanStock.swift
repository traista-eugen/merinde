import Foundation

/// A planned meal with what is known about it.
struct PlannedDish: Identifiable {
    let meal: PlannedMeal
    /// Nil when the recipe was deleted.
    let recipe: Recipe?
    let variant: RecipeVariant?
    /// For the servings of this meal.
    let content: RecipeContent?
    /// Nil until the pantry is loaded, and for a meal that is cooked.
    let stock: RecipeStock?
    /// Ingredients it uses that would go bad within the week.
    let expiring: [String]

    var id: PlannedMeal.ID { meal.id }
}

/// The plan against the pantry: each meal counts on what the ones before it leave.
struct PlanStock {
    let dishes: [PlannedDish]
    /// How many pantry items expire within the week, and how many of them the plan uses.
    let expiring: Int
    let used: Int

    private static let week = 7

    /// `meals` in the order they are eaten; `pantry` is nil until it is loaded.
    init(_ meals: [PlannedMeal], recipes: [Recipe], pantry: [PantryItem]?, today: Day = Day()) {
        var found: [RecipeVariant.ID: (Recipe, RecipeVariant)] = [:]
        for recipe in recipes { for variant in recipe.variants { found[variant.id] = (recipe, variant) } }
        let soon = Set((pantry ?? []).filter { item in
            !item.amount.isOut && item.expiresOn.map { (0...Self.week).contains($0.days(since: today)) } ?? false
        }.map(\.id))

        var left: [PantryItem.ID: PantryAmount] = [:]
        var used: Set<PantryItem.ID> = []
        var indexes: [Day: PantryIndex] = [:]
        dishes = meals.map { meal in
            let known = meal.variantID.flatMap { found[$0] }
            let content = known.map { $0.1.current.content.scaled(to: meal.servings ?? $0.1.current.content.servings) }
            var stock: RecipeStock?
            var names: [String] = []
            if let pantry, let content, !meal.isCooked {
                let day = meal.place.day
                // What will be off by then has to be bought.
                let index = indexes[day] ?? PantryIndex(pantry.filter { $0.expiresOn.map { $0 >= day } ?? true })
                indexes[day] = index
                let result = RecipeStock(content.ingredients, in: index, left: &left)
                for (ingredient, one) in zip(content.ingredients, result.ingredients) {
                    let items = soon.intersection(one.uses.map(\.item) + [one.item].compactMap { $0 })
                    if !items.isEmpty { names.append(ingredient.name) }
                    used.formUnion(items)
                }
                stock = result
            }
            return PlannedDish(
                meal: meal, recipe: known?.0, variant: known?.1, content: content, stock: stock, expiring: names.uniqued())
        }
        expiring = soon.count
        self.used = used.count
    }
}
