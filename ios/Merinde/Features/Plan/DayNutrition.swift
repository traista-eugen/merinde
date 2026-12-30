import Foundation

/// What one person eats on a day: one serving of each of their dishes, or on their own phone the parts they take
/// ([rules](../../../../docs/nutrition.md#per-day)). A day has no single number for everyone.
struct DayNutrition: Equatable, Sendable {
    struct Dish: Equatable, Sendable {
        let meal: Meal
        /// Nil for a recipe that was deleted or couldn't be loaded, or that the server says nothing about.
        let nutrition: RecipeNutrition?
        var servings = 1.0
    }

    private(set) var values = RecipeNutrition.Values()
    private(set) var isEstimated = false
    /// A dish that is counted has something in it that isn't.
    private(set) var isIncomplete = false
    /// The meals of the dishes without numbers.
    private(set) var without: [Meal] = []

    /// Nil when no dish has numbers.
    init?(_ dishes: [Dish]) {
        var isEmpty = true
        for dish in dishes {
            guard let nutrition = dish.nutrition, let one = nutrition.perServing else {
                without.append(dish.meal)
                continue
            }
            isEmpty = false
            values.kcal += one.kcal * dish.servings
            values.protein += one.protein * dish.servings
            values.carbs += one.carbs * dish.servings
            values.fat += one.fat * dish.servings
            values.saturated += one.saturated * dish.servings
            isEstimated = isEstimated || nutrition.isEstimated
            isIncomplete = isIncomplete || nutrition.isIncomplete
        }
        guard !isEmpty else { return nil }
        without = without.uniqued()
    }

    /// People with the same dishes that day.
    struct Group: Equatable, Sendable {
        /// Nil for everyone in the household.
        let people: Set<UUID>?
        let total: DayNutrition
    }

    /// What someone has at these meals. Empty when they aren't eating at any.
    static func dishes(of person: UUID, at tables: [MealTable]) -> [PlannedMeal] { tables.compactMap { $0.dish(of: person) } }

    /// The day of everyone, `tables` being its meals. Those with the same dishes are together, and who has none, or none
    /// with numbers, is in no group.
    static func groups(of tables: [MealTable], gone: Set<UUID> = [], nutrition: (PlannedMeal) -> RecipeNutrition?) -> [Group] {
        // Also those the server named whom this phone doesn't know yet.
        let everyone = tables.reduce(into: Set<UUID>()) { all, table in
            all.formUnion(table.members)
            for seat in table.seats { all.formUnion(seat.eaters ?? []) }
        }.subtracting(gone)
        var groups: [(food: [Food], people: Set<UUID>, dishes: [PlannedMeal])] = []
        for person in everyone.sorted(by: { $0.uuidString < $1.uuidString }) {
            let dishes = dishes(of: person, at: tables), food = dishes.map(Food.init)
            if let index = groups.firstIndex(where: { $0.food == food }) {
                groups[index].people.insert(person)
            } else {
                groups.append((food, [person], dishes))
            }
        }
        return groups.compactMap { group in
            DayNutrition(group.dishes.map { Dish(meal: $0.place.meal, nutrition: nutrition($0)) }).map {
                Group(people: group.people == everyone ? nil : group.people, total: $0)
            }
        }
        // The most people first.
        .sorted { ($0.people?.count ?? .max) > ($1.people?.count ?? .max) }
    }

    /// The same recipe is the same food, also as someone's own dish.
    private struct Food: Equatable {
        let place: MealPlace
        let recipe: UUID

        init(_ dish: PlannedMeal) { (place, recipe) = (dish.place, dish.variantID ?? dish.id) }
    }
}

extension PlanModel {
    /// A line for each group of people of that day, from the dishes on screen.
    func nutrition(on day: Day, _ stock: PlanStock) -> [DayNutrition.Group] {
        let shown = stock.dishes.filter { $0.meal.place.day == day }
        let numbers = shown.reduce(into: [:]) { $0[$1.id] = $1.variant?.current.nutrition }
        let tables = shown.map(\.meal.place).uniqued().compactMap(table(at:))
        return DayNutrition.groups(of: tables, gone: gone()) { numbers[$0.id] }
    }
}

extension NutritionText {
    /// "~1,850 kcal · 86 g protein"
    static func total(_ day: DayNutrition) -> String {
        String(localized: "\(calories(day.values.kcal, isEstimated: day.isEstimated)) · \(grams(day.values.protein)) protein")
    }

    /// "lunch: calories not known · some ingredients aren't counted". Nil when nothing is missing.
    static func missing(_ day: DayNutrition) -> String? {
        let meals = day.without.isEmpty ? nil : String(localized: "\(PlanText.meals(Set(day.without))): calories not known")
        let lines = [meals, day.isIncomplete ? someMissing : nil].compactMap(\.self)
        return lines.isEmpty ? nil : lines.joined(separator: " · ")
    }

    /// "For Ioana and you: ~1,850 kcal · 86 g protein", or "… per person" for a whole household.
    static func line(_ group: DayNutrition.Group, in household: HouseholdInfo?, total: String) -> String {
        if let people = group.people { return String(localized: "For \(PlanText.names(people, in: household)): \(total)") }
        return (household?.members.count ?? 0) > 1 ? String(localized: "\(total) per person") : total
    }

    /// "One serving of each dish: For Ioana and you: about 1,850 kilocalories, protein: 86 grams, lunch: calories not known"
    static func spoken(_ group: DayNutrition.Group, in household: HouseholdInfo?) -> String {
        let day = group.total
        let total = "\(spokenCalories(day.values.kcal, isEstimated: day.isEstimated)), \(String(localized: "protein: \(spokenGrams(day.values.protein))"))"
        let numbers = "\(String(localized: "One serving of each dish")): \(line(group, in: household, total: total))"
        return [numbers, missing(day)].compactMap(\.self).joined(separator: ", ")
    }
}
