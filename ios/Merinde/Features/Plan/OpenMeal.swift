import Foundation

/// The planned dish that a recipe is open for. It counts only on that screen, not for the recipe elsewhere, and changing
/// it there doesn't change the plan. Who eats it is read from the plan each time: someone may be given it, or lose
/// another dish, while it is open.
struct OpenMeal: Hashable {
    private struct Servings: Hashable {
        let count: Int
        /// What the recipe was written for then. "Make it for 8" is about the number on the stepper too.
        let written: Int
    }

    /// In the plan, when it was opened.
    let id: PlannedMeal.ID?
    let place: MealPlace?
    let variant: RecipeVariant.ID
    /// "Mihai isn't eating", on this screen.
    private(set) var tapped: Set<UUID> = []
    /// Undo: also those whom the plan leaves out.
    private(set) var countsEveryone = false
    private var servings: [RecipeVariant.ID: Servings] = [:]

    init(servings: Int?, of variant: RecipeVariant, id: PlannedMeal.ID? = nil, place: MealPlace? = nil) {
        (self.id, self.place, self.variant) = (id, place, variant.id)
        if let servings { setServings(servings, of: variant) }
    }

    mutating func leaveOut(_ person: UUID) { tapped.insert(person) }
    mutating func count(_ people: Set<UUID>) { tapped.subtract(people) }
    mutating func countTapped() { tapped = [] }
    mutating func countEveryone() { (tapped, countsEveryone) = ([], true) }
    /// Whom the plan leaves out has changed: whoever eats it only now counts, also when they were tapped before.
    mutating func planChanged(from old: Set<UUID>, to new: Set<UUID>) { count(old.subtracting(new)) }

    /// Nil when it is as for the recipe elsewhere.
    func servings(of variant: RecipeVariant) -> Int? {
        servings[variant.id].flatMap { $0.written == variant.current.content.servings ? $0.count : nil }
    }

    mutating func setServings(_ count: Int, of variant: RecipeVariant) {
        servings[variant.id] = Servings(count: count, written: variant.current.content.servings)
    }
}

extension PlanModel {
    /// What the recipe is open for, as it is in the plan now. `shown` is the variant on screen: when the meal has a dish of
    /// it, that is the one, whoever's it is. Else it is the dish that was opened. Saved again, that has a new id: then it is
    /// what has its recipe at that meal.
    func dishes(of open: OpenMeal, showing shown: RecipeVariant.ID? = nil) -> [PlannedMeal] {
        for variant in [shown, open.variant].compactMap(\.self) {
            let same = meals.filter { $0.variantID == variant && ($0.id == open.id || $0.place == open.place) }
            if !same.isEmpty { return same.first { $0.id == open.id }.map { [$0] } ?? same }
        }
        return []
    }

    /// Whom the plan leaves out of it. Nobody when it isn't in the plan any more: then everyone counts.
    func leftOut(of open: OpenMeal, showing shown: RecipeVariant.ID? = nil) -> Set<UUID> {
        let away = dishes(of: open, showing: shown).map(notEating)
        return away.dropFirst().reduce(away.first ?? []) { $0.intersection($1) }
    }

    /// With those who were tapped on the screen.
    func leavesOut(_ open: OpenMeal, showing shown: RecipeVariant.ID? = nil) -> Set<UUID> {
        (open.countsEveryone ? [] : leftOut(of: open, showing: shown)).union(open.tapped)
    }

    /// The dish and who eats it, when others at its meal eat something else.
    func separate(_ open: OpenMeal, showing shown: RecipeVariant.ID? = nil) -> MealTable.Seat? {
        let ids = dishes(of: open, showing: shown).map(\.id)
        guard let place = open.place, let table = table(at: place), table.seats.count > 1 else { return nil }
        let seats = table.seats.filter { ids.contains($0.dish.id) }
        // Of several with the same recipe the shared one, or those of all own ones.
        guard var seat = seats.first, !seat.dish.isShared else { return seats.first }
        seat.eaters = seats.reduce(into: Set()) { $0.formUnion($1.eaters ?? []) }
        return seat
    }
}
