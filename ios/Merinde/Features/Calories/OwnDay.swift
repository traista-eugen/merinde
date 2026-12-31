import SwiftUI

/// What the person themselves takes of a planned dish, with its calories. Only ever theirs: nobody sees another's calories.
struct OwnPart: Equatable {
    let size: Double
    /// Of that part. Nil when the dish has none.
    let kcal: Double?

    /// Nil when they don't eat it.
    init?(_ dish: PlannedMeal, of person: UUID, _ nutrition: RecipeNutrition?) {
        guard let part = dish.parts.first(where: { $0.person == person }) else { return nil }
        size = part.size
        kcal = nutrition?.perServing.map { $0.kcal * DishShares(dish).served(part.size) }
    }

    /// "Your part: 1¼ · ~700 kcal"
    var shown: String {
        String(localized: "Your part: \([Amount.number(size), kcal.map(PortionText.calories)].compactMap(\.self).joined(separator: " · "))")
    }

    var spoken: String {
        String(localized: "Your part: \([PortionText.servings(size), kcal.map(PortionText.spokenCalories)].compactMap(\.self).joined(separator: ", "))")
    }
}

extension PlanModel {
    /// A day of this person, with the parts they take. Nil when none of their dishes has numbers.
    func nutrition(of person: UUID, on day: Day, _ nutrition: (PlannedMeal) -> RecipeNutrition?) -> DayNutrition? {
        DayNutrition(ownDishes(of: person, on: day).map { dish in
            let part = dish.parts.first { $0.person == person }?.size ?? 1
            return DayNutrition.Dish(meal: dish.place.meal, nutrition: nutrition(dish), servings: DishShares(dish).served(part))
        })
    }

    func ownDishes(of person: UUID, on day: Day) -> [PlannedMeal] {
        DayNutrition.dishes(of: person, at: Set(meals.filter { $0.place.day == day }.map(\.place)).sorted().compactMap(table(at:)))
            // The server knows best who eats it.
            .filter { dish in dish.parts.isEmpty || dish.parts.contains { $0.person == person } }
    }
}

/// "~1,300 of 2,000 kcal", with a lock. Nothing else about it: no colour, no praise, no warning.
struct OwnDayTotal: View {
    let total: DayNutrition
    let goal: CalorieGoal

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "lock").imageScale(.small)
            Text(verbatim: PortionText.day(total.values.kcal, of: goal))
        }
        .font(.footnote)
        .fontWeight(.regular)
        .monospacedDigit()
        .foregroundStyle(Color.inkSecondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Only you see this: \(PortionText.spokenDay(total.values.kcal, of: goal))"))
    }
}

extension PortionText {
    static func day(_ kcal: Double, of goal: CalorieGoal) -> String {
        String(localized: "\(NutritionText.energy(kcal, isEstimated: true)) of \(NutritionText.number(Double(goal.kcal), to: 1)) kcal")
    }

    static func spokenDay(_ kcal: Double, of goal: CalorieGoal) -> String {
        String(localized: "\(spokenCalories(kcal)) planned of \(NutritionText.number(Double(goal.kcal), to: 1))")
    }

    static func spokenCalories(_ kcal: Double) -> String { NutritionText.spokenCalories(kcal, isEstimated: true) }
}

/// On a recipe opened from the plan: how that day looks against the goal, meal by meal.
struct OwnDayCard: View {
    @Environment(PlanModel.self) private var plan
    @Environment(RecipesModel.self) private var recipes
    let day: Day
    let person: UUID
    let goal: CalorieGoal

    private struct Row {
        let meal: Meal
        let text: String
        var kcal: Double?
    }

    var body: some View {
        let dishes = plan.ownDishes(of: person, on: day)
        if let total = plan.nutrition(of: person, on: day, { nutrition($0) }) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Your \(day.weekdayName)", systemImage: "lock")
                    .font(.headline)
                    .foregroundStyle(Color.ink)
                    .accessibilityLabel(Text("Your \(day.weekdayName), only you see this"))
                    .accessibilityAddTraits(.isHeader)
                ForEach(rows(dishes), id: \.meal) { row in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(verbatim: row.text)
                        Spacer(minLength: 0)
                        if let kcal = row.kcal {
                            Text(verbatim: PortionText.calories(kcal))
                                .monospacedDigit()
                                .accessibilityLabel(Text(verbatim: PortionText.spokenCalories(kcal)))
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                Divider().overlay(Color.hairline)
                Text("Planned: \(PortionText.day(total.values.kcal, of: goal))")
                    .monospacedDigit()
                    .foregroundStyle(Color.ink)
                    .accessibilityLabel(Text(verbatim: PortionText.spokenDay(total.values.kcal, of: goal)))
                if let missing = NutritionText.missing(total) { Text(verbatim: missing).font(.footnote) }
            }
            .font(.subheadline)
            .foregroundStyle(Color.inkSecondary)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func nutrition(_ dish: PlannedMeal) -> RecipeNutrition? {
        dish.variantID.flatMap { id in recipes.recipe(ofVariant: id)?.variants.first { $0.id == id } }?.current.nutrition
    }

    private func rows(_ dishes: [PlannedMeal]) -> [Row] {
        Meal.allCases.compactMap { meal in
            if let dish = dishes.first(where: { $0.place.meal == meal }) {
                let title = dish.variantID.flatMap(recipes.recipe(ofVariant:))?.title ?? String(localized: "This recipe was deleted")
                return Row(meal: meal, text: "\(meal.title) · \(title)", kcal: OwnPart(dish, of: person, nutrition(dish))?.kcal)
            }
            guard Meal.planned.contains(meal) else { return nil }
            // It may be planned for the others.
            let isPlanned = !plan.dishes(at: MealPlace(day: day, meal: meal)).isEmpty
            return Row(meal: meal, text: isPlanned ? String(localized: "\(meal.title) · not eating") : String(localized: "\(meal.title) · not planned"))
        }
    }
}
