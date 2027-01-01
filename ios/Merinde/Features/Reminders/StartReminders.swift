import Foundation

/// A planned meal that this phone says when to start ([Ready by](../../../../docs/cooking-times.md#2-ready-by)).
struct MealToStart: Equatable, Sendable {
    let meal: PlannedMeal.ID
    let place: MealPlace
    /// Of its recipe.
    let title: String
    /// The name of the first step, if it has one.
    let first: String?
    let start: CookingStart
}

extension PlanModel {
    /// The dishes this person cooks, or nobody in particular does, that have a time. Without those that are cooked, and
    /// without the one on the stove and those of its meal that start later: whoever cooks is in the kitchen by then. Unless they
    /// put cooking aside.
    func toStart(_ recipes: RecipesModel, in household: HouseholdInfo, cooking: Cooking? = nil) -> [MealToStart] {
        let stove = cooking.flatMap { dish(for: $0.target, $0.variant) }
        let since = stove.flatMap { dish in
            dish.variantID.flatMap(recipes.variant).flatMap { start(of: dish, $0.current, in: household)?.start }
        }
        return meals.compactMap { meal in
            guard !meal.isCooked, cook(of: meal) ?? household.currentUserID == household.currentUserID,
                let variantID = meal.variantID, let recipe = recipes.recipe(ofVariant: variantID),
                let version = recipe.variants.first(where: { $0.id == variantID })?.current, let start = start(of: meal, version, in: household)
            else { return nil }
            if meal.id == stove?.id { return nil }
            if let since, cooking?.asideSince == nil, meal.place == stove?.place, start.start >= since { return nil }
            let first = version.times?.steps.first?.name?.trimmingCharacters(in: .whitespaces)
            return MealToStart(meal: meal.id, place: meal.place, title: recipe.title, first: first?.isEmpty == false ? first : nil, start: start)
        }
    }

    /// Nil without a time.
    func start(of meal: PlannedMeal, _ version: RecipeVersion, in household: HouseholdInfo?) -> CookingStart? {
        meal.timing.ready.time(usual: household?.mealTimes[meal.place.meal]).map { CookingStart($0, on: meal.place.day, version) }
    }
}

enum StartReminders {
    /// iOS keeps 64 pending notifications per app, and expiry reminders are at most 28. This is every meal of a week.
    static let limit = 21
    /// "In 10 minutes".
    static let putOffBy = 10

    /// Of several dishes at a meal, the one to be reminded of: one reminder is enough to be in the kitchen. The first to
    /// start, unless its start has passed and nobody said so, as when it was planned too late: then the next. `announced`
    /// are the starts that had a reminder (see `announced`).
    static func oneForEachMeal(
        _ dishes: [MealToStart], announced: [PlannedMeal.ID: Date] = [:], now: Date = Date()
    ) -> [MealToStart] {
        dishes.map(\.place).uniqued().compactMap { place in
            let all = dishes.filter { $0.place == place }.sorted { $0.start.start < $1.start.start }
            let told = all.first { $0.start.start <= now && announced[$0.meal] == $0.start.start }
            return told ?? all.first { $0.start.start > now } ?? all.first
        }
    }

    /// The starts that these reminders tell about, those told the evening before, and those of `before` that have come. One
    /// that was unscheduled before it came is in none.
    static func announced(
        _ reminders: [Reminder], _ meals: [MealToStart], told: [PlannedMeal.ID: Date], before: [PlannedMeal.ID: Date], now: Date = Date()
    ) -> [PlannedMeal.ID: Date] {
        let scheduled = Set(reminders.compactMap(\.meal)), yesterday = now.addingTimeInterval(-24 * 3600)
        let came = before.filter { _, start in start <= now && start > yesterday }.merging(told) { $1 }
        return meals.filter { scheduled.contains($0.meal) }.reduce(into: came) { $0[$1.meal] = $1.start.start }
    }

    /// One for each meal, the soonest first. `putOff` is until when someone put it off, and `told` which starts got
    /// their reminder the evening before (see `told`).
    static func make(
        _ meals: [MealToStart], putOff: [PlannedMeal.ID: Date] = [:], told: [PlannedMeal.ID: Date] = [:], now: Date = Date(),
        calendar: Calendar = .current
    ) -> [Reminder] {
        meals.compactMap { meal -> (at: Date, reminder: Reminder)? in
            // Only a start that has come can be put off. When the meal was moved since, the new start counts.
            if let later = putOff[meal.meal], later > now, meal.start.start <= now {
                return (later, reminder(meal, at: later, isEarly: false, calendar))
            }
            return meal.start.reminder(after: now, told: told[meal.meal], calendar: calendar).map { ($0.at, reminder(meal, at: $0.at, isEarly: $0.isEarly, calendar)) }
        }
        .sorted { ($0.at, $0.reminder.id) < ($1.at, $1.reminder.id) }.prefix(limit).map(\.reminder)
    }

    /// The starts that these reminders tell about the evening before, and those of `before` whose evening has passed:
    /// they were told. One that was unscheduled before it came is in neither.
    static func told(
        _ reminders: [Reminder], _ meals: [MealToStart], before: [PlannedMeal.ID: Date], now: Date = Date(), calendar: Calendar = .current
    ) -> [PlannedMeal.ID: Date] {
        let early = Set(reminders.filter(\.isEarly).compactMap(\.meal))
        let came = before.filter { _, start in
            start > now && CookingStart.eveningBefore(start, calendar: calendar).map { $0 <= now } ?? false
        }
        return meals.filter { early.contains($0.meal) }.reduce(into: came) { $0[$1.meal] = $1.start.start }
    }

    /// The ids of the reminders that may stay on the Lock Screen: of meals whose time to start has come, or that were
    /// told about the evening before. Not of one that is gone, cooked, someone else's or later now.
    static func current(
        _ meals: [MealToStart], told: [PlannedMeal.ID: Date], now: Date = Date(), calendar: Calendar = .current
    ) -> Set<String> {
        // One may be coming just now.
        let soon = now.addingTimeInterval(60)
        return Set(meals.filter { meal in
            let start = meal.start.start
            guard start > soon else { return true }
            return told[meal.meal] == start && meal.start.eveningBefore(calendar: calendar).map { $0 <= soon } ?? false
        }.map { Reminder.startID($0.meal) })
    }

    private static func reminder(_ meal: MealToStart, at date: Date, isEarly: Bool, _ calendar: Calendar) -> Reminder {
        let time = ReadyByText.time(meal.start.start, calendar: calendar), ready = ReadyByText.time(meal.start.ready, calendar: calendar)
        let title = !isEarly ? String(localized: "Time to start: \(meal.title)")
            : Day(meal.start.start, calendar: calendar) == Day(date, calendar: calendar)
            ? String(localized: "Start at \(time) tonight: \(meal.title)") : String(localized: "Start at \(time) tomorrow: \(meal.title)")
        let body = [String(localized: "Ready by \(ready)."), meal.first.map { String(localized: "First: \($0).") }]
        return Reminder(
            kind: .start, day: Day(date, calendar: calendar), minutes: TimeOfDay(date, calendar: calendar).minutes, title: title,
            body: body.compactMap { $0 }.joined(separator: " "), meal: meal.meal, isEarly: isEarly)
    }
}
