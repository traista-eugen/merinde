import Foundation

/// Who eats what at one meal ([rules](../../../../docs/portions.md#6-separate-food-for-some-of-you)). Everyone in the
/// household has one of its dishes, or none. Changes are made here and saved as a whole.
struct MealTable: Equatable, Sendable {
    /// What someone gets instead of what they have.
    enum Food: Equatable, Sendable {
        /// A dish of this meal, also the shared one.
        case dish(PlannedMeal.ID)
        /// One of their own.
        case recipe(RecipeVariant.ID)
        /// They aren't eating at home.
        case nothing
    }

    struct Seat: Equatable, Sendable {
        let dish: PlannedMeal
        /// Everyone, for a household this phone doesn't know yet.
        var eaters: Set<UUID>?
    }

    /// As many as the server takes, for now. A meal can have more all the same.
    static let maxOwn = 2

    let place: MealPlace
    /// The shared dish first.
    let seats: [Seat]
    /// Left out by name.
    let leftOut: Set<UUID>
    let members: Set<UUID>

    /// `dishes` are all of the meal. `gone` have left the household, though an older answer may still name them.
    /// When in doubt, someone eats the shared dish: a warning too many is fine, a missing one isn't.
    init?(_ dishes: [PlannedMeal], members: Set<UUID>, gone: Set<UUID> = []) {
        guard let first = dishes.first else { return nil }
        let leftOut = dishes.filter(\.isShared).reduce(into: Set()) { $0.formUnion($1.leftOut) }.subtracting(gone)
        func own(_ dish: PlannedMeal) -> Set<UUID> { (dish.isCooked ? dish.eaters : nil) ?? (dish.forPeople ?? []).subtracting(gone) }
        let separate = dishes.filter { !$0.isShared }.reduce(into: Set()) { $0.formUnion(own($1)) }
        place = first.place
        self.members = members
        self.leftOut = leftOut.subtracting(separate)
        seats = dishes.map { dish in
            // Those who ate a cooked dish don't change.
            if dish.isShared {
                return Seat(dish: dish, eaters: (dish.isCooked ? dish.eaters : nil) ?? members.without(leftOut.union(separate)))
            }
            return Seat(dish: dish, eaters: own(dish))
        }
    }

    var dishes: [PlannedMeal] { seats.map(\.dish) }
    var shared: PlannedMeal? { dishes.first(where: \.isShared) }
    var isCooked: Bool { dishes.contains(where: \.isCooked) }

    func eaters(of dish: PlannedMeal.ID) -> Set<UUID>? { seats.first { $0.dish.id == dish }?.eaters }

    /// Nil when they aren't eating, or joined after their dish was cooked.
    func dish(of person: UUID) -> PlannedMeal? {
        (seats.first { $0.eaters?.contains(person) == true } ?? seats.first { $0.eaters == nil })?.dish
    }

    /// Everyone who may sit at it: also who joined after the shared dish was cooked, and so has none.
    var people: Set<UUID> { seats.reduce(into: members.subtracting(leftOut)) { $0.formUnion($1.eaters ?? []) } }

    /// Nobody moves to a cooked dish or away from one.
    func canChange(_ person: UUID) -> Bool { dish(of: person)?.isCooked != true }

    /// Whether there is a place for one more own dish, once they have left the one they have.
    func hasRoom(for person: UUID) -> Bool {
        seats.filter { !$0.dish.isShared && ($0.dish.isCooked || $0.eaters != [person]) }.count < Self.maxOwn
    }

    /// For the AI, which plans all dishes again.
    var own: [OwnWish] { seats.filter { !$0.dish.isShared }.map { OwnWish(people: $0.eaters ?? []) } }

    /// The meal with something else for someone. Nil when that can't be.
    func giving(_ food: Food, to person: UUID) -> MealChoice? {
        guard members.contains(person), canChange(person) else { return nil }
        var away = leftOut
        away.remove(person)
        var people = seats.map { ($0.eaters ?? members).subtracting([person]) }
        var added: DishChoice?
        switch food {
        case .nothing:
            // For nobody, it would be for everyone again.
            guard !people.allSatisfy(\.isEmpty) else { return nil }
            away.insert(person)
        case .dish(let id):
            guard let index = seats.firstIndex(where: { $0.dish.id == id }), !seats[index].dish.isCooked else { return nil }
            people[index].insert(person)
        case .recipe(let variant):
            guard hasRoom(for: person) else { return nil }
            added = DishChoice(food: .recipe(variant), servings: 1, people: [person])
        }
        return choice(people, away: away, adding: added)
    }

    /// The meal with another recipe for one of its dishes. The people stay.
    func replacing(_ id: PlannedMeal.ID, with variant: RecipeVariant.ID, servings: Int) -> MealChoice? {
        guard let index = seats.firstIndex(where: { $0.dish.id == id }), !seats[index].dish.isCooked else { return nil }
        return choice(seats.map { $0.eaters ?? members }, away: leftOut, recipe: (index, variant, servings))
    }

    private func choice(
        _ people: [Set<UUID>], away: Set<UUID>, adding: DishChoice? = nil, recipe: (index: Int, variant: RecipeVariant.ID, servings: Int)? = nil
    ) -> MealChoice? {
        var shared: DishChoice?, own: [DishChoice] = []
        for (index, seat) in seats.enumerated() {
            let dish = seat.dish
            var next = DishChoice(food: .stays(dish.id))
            // A cooked dish only stays with the people it has, and those aren't sent.
            if !dish.isCooked {
                if let recipe, recipe.index == index { next = DishChoice(food: .recipe(recipe.variant), servings: recipe.servings) }
                let (before, now) = ((seat.eaters ?? members).count, people[index].count)
                // Someone who set it for more keeps that.
                if recipe?.index != index, now > 0, now != before, dish.servings == before { next.servings = now }
                if !dish.isShared { next.people = people[index] }
            }
            if dish.isShared {
                shared = next
            } else if dish.isCooked || !people[index].isEmpty {
                own.append(next)
            }
        }
        if let adding { own.append(adding) }
        guard let shared else { return nil }
        return MealChoice(slot: MealSlot(place, replaces: dishes.map(\.id), leftOut: away), shared: shared, own: own)
    }
}
