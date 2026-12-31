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
    /// Those an own dish is for, nil for the shared one.
    let people: Set<UUID>?
    let variant: RecipeVariant.ID
    /// "Mihai isn't eating", on this screen.
    private(set) var tapped: Set<UUID> = []
    /// Undo: also those whom the plan leaves out.
    private(set) var countsEveryone = false
    /// What the plan is for, however many the recipe is written for.
    private var planned: [RecipeVariant.ID: Int] = [:]
    /// Picked on this screen, only to look at or to cook.
    private var picked: [RecipeVariant.ID: Servings] = [:]

    init(planned: Int?, of variant: RecipeVariant, id: PlannedMeal.ID? = nil, place: MealPlace? = nil, people: Set<UUID>? = nil) {
        (self.id, self.place, self.people, self.variant) = (id, place, people, variant.id)
        show(variant, planned: planned)
    }

    mutating func leaveOut(_ person: UUID) { tapped.insert(person) }
    mutating func count(_ people: Set<UUID>) { tapped.subtract(people) }
    mutating func countTapped() { tapped = [] }
    mutating func countEveryone() { (tapped, countsEveryone) = ([], true) }
    /// Whom the plan leaves out has changed: whoever eats it only now counts, also when they were tapped before.
    mutating func planChanged(from old: Set<UUID>, to new: Set<UUID>) { count(old.subtracting(new)) }

    /// Nil when it is as for the recipe elsewhere.
    func servings(of variant: RecipeVariant) -> Int? {
        picked[variant.id].flatMap { $0.written == variant.current.content.servings ? $0.count : nil } ?? planned[variant.id]
    }

    mutating func setServings(_ count: Int, of variant: RecipeVariant) {
        picked[variant.id] = Servings(count: count, written: variant.current.content.servings)
    }

    /// It has the servings of its dish, also when someone takes more of it meanwhile. What was picked here stays.
    mutating func show(_ variant: RecipeVariant, planned: Int?) {
        if let planned { self.planned[variant.id] = planned }
    }
}

extension PlanModel {
    /// What the recipe is open for, as it is in the plan now. `shown` is the variant on screen: when the meal has a dish of
    /// it, that is the one, whoever's it is. Else it is the dish that was opened. Saved again, that has a new id: then it is
    /// what has its recipe at that meal. Several with the same recipe all count, the opened one first: a change of the
    /// recipe is for everyone who has it.
    func dishes(of open: OpenMeal, showing shown: RecipeVariant.ID? = nil) -> [PlannedMeal] {
        for variant in [shown, open.variant].compactMap(\.self) {
            let same = meals.filter { $0.variantID == variant && ($0.id == open.id || $0.place == open.place) }
            if !same.isEmpty { return same.filter { $0.id == open.id } + same.filter { $0.id != open.id } }
        }
        return []
    }

    /// Whom the plan leaves out of it. Nobody when it isn't in the plan any more: then everyone counts.
    func leftOut(of open: OpenMeal, showing shown: RecipeVariant.ID? = nil) -> Set<UUID> {
        let away = dishes(of: open, showing: shown).map(notEating)
        return away.dropFirst().reduce(away.first ?? []) { $0.intersection($1) }
    }

    /// The one with the variant on screen: `person`'s, when several have it. Nil when the meal has none.
    func dish(of open: OpenMeal, showing shown: RecipeVariant.ID, for person: UUID? = nil) -> PlannedMeal? {
        let same = dishes(of: open, showing: shown).filter { $0.variantID == shown }
        return same.first { dish in dish.parts.contains { $0.person == person } } ?? same.first
    }

    /// Those of the dish with the variant on screen, as cooked or as planned. Nil when the meal has none.
    func servings(of open: OpenMeal, showing shown: RecipeVariant.ID) -> Int? {
        dish(of: open, showing: shown).flatMap { $0.cookedServings ?? $0.planned }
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
        // Of several with the same recipe the shared one if it is among them, for those of all.
        guard var seat = seats.first else { return nil }
        seat.eaters = seats.contains { $0.eaters == nil } ? nil : seats.reduce(into: Set()) { $0.formUnion($1.eaters ?? []) }
        return seat
    }
}
