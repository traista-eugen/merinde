import Foundation

/// Which planned dish "Cooked it" marks, from cooking mode and from the sheet on the recipe
/// ([Cooked it](../../../../docs/design/recipes.md#cooked-it-sheet-medium)). Never one of a later day.
enum CookedTarget: Equatable, Sendable {
    /// Opened from this one: it or none.
    case dish(Cooking.Meal)
    /// Opened from Recipes: of those of this day that aren't cooked yet, the one whose time is nearest.
    case recipe(on: Day)
    /// Opened from a meal, but it isn't what the meal has.
    case nothing

    var day: Day? {
        switch self {
        case .dish(let meal): meal.place.day
        case .recipe(let day): day
        case .nothing: nil
        }
    }

    /// Saved again, a dish has a new id. It is the same one when it is for the same people: someone else's isn't.
    /// `usual` are the household's times, for a meal without its own.
    func find(_ variant: RecipeVariant.ID, in meals: [PlannedMeal], now: Date = Date(), usual: [Meal: TimeOfDay] = [:]) -> PlannedMeal? {
        switch self {
        case .dish(let meal):
            meals.first { $0.id == meal.id }
                ?? meals.first { $0.place == meal.place && $0.variantID == variant && $0.forPeople == meal.people }
        case .recipe(let day):
            meals.filter { $0.place.day == day && $0.variantID == variant && !$0.isCooked }.min { $0.distance(to: now, usual) < $1.distance(to: now, usual) }
        case .nothing: nil
        }
    }
}

private extension PlannedMeal {
    func distance(to now: Date, _ usual: [Meal: TimeOfDay]) -> TimeInterval {
        abs((timing.ready.time(usual: usual[place.meal]) ?? place.meal.suggestedTime).on(place.day).timeIntervalSince(now))
    }
}

extension PlanModel {
    /// What "Cooked it" marks now, in the plan as it is here or in `others`.
    func dish(for target: CookedTarget, _ variant: RecipeVariant.ID, in others: [PlannedMeal]? = nil, now: Date = Date()) -> PlannedMeal? {
        target.find(variant, in: others ?? meals, now: now, usual: usualTimes())
    }

    /// `shown` is the variant on screen. Another one than was opened can be what someone else has at that meal: the page is
    /// about their dish then.
    func target(of open: OpenMeal, showing shown: RecipeVariant.ID) -> CookedTarget {
        guard shown != open.variant else {
            guard let id = open.id, let place = open.place else { return .nothing }
            return .dish(Cooking.Meal(id: id, place: place, people: open.people))
        }
        let same = meals.filter { $0.variantID == shown && $0.place == open.place }
        return (same.first { $0.forPeople == open.people } ?? same.first).map { .dish(Cooking.Meal($0)) } ?? .nothing
    }
}
