import Foundation

enum Meal: String, Codable, CodingKeyRepresentable, CaseIterable, Comparable, Sendable {
    case breakfast, lunch, dinner
    /// Never planned by the app, but the backend has it.
    case snack

    /// The ones the plan offers.
    static let planned: [Meal] = [.breakfast, .lunch, .dinner]

    static func < (lhs: Meal, rhs: Meal) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }

    /// Too late to plan it for today.
    func isOver(at date: Date, calendar: Calendar = .current) -> Bool {
        let hour = calendar.component(.hour, from: date)
        return switch self {
        case .breakfast: hour >= 11
        case .lunch: hour >= 16
        case .dinner, .snack: hour >= 23
        }
    }
}

/// One meal of a day.
struct MealPlace: Hashable, Comparable, Sendable {
    let day: Day
    let meal: Meal

    static func < (lhs: MealPlace, rhs: MealPlace) -> Bool { (lhs.day, lhs.meal) < (rhs.day, rhs.meal) }
}

/// A dish of a meal in the household's plan. Most meals have one, the shared one; others can be for people who are named
/// ([rules](../../../../docs/portions.md#6-separate-food-for-some-of-you)). Another recipe, other people or other servings
/// always make a new one, so `id` says which one was seen.
struct PlannedMeal: Identifiable, Equatable, Sendable {
    let id: UUID
    let place: MealPlace
    /// 0 is the shared one. How many others there can be is up to the server.
    var dish = 0
    /// Those an own dish is for. Nil for the shared one, which is for everyone else.
    var forPeople: Set<UUID>?
    /// Nil when its recipe was deleted.
    let variantID: RecipeVariant.ID?
    /// How many to cook, when someone chose it. Only such a number is ever sent. Nil when it is worked out: see `toCook`.
    let servings: Int?
    /// What to cook either way, as the server says: the recipe and the missing list are for this many.
    var toCook: Int?
    /// Who takes how many servings, in the order they joined. It doesn't say where that comes from.
    var parts: [EaterPart] = []
    /// What came out of the pot, once someone said it.
    var cooked = CookedDish()
    /// Those who were left out by name. Everyone else eats it, also who joins after it was planned.
    var leftOut: Set<UUID> = []
    /// Who the others are, when the server was asked. Nil for everyone. Who ate a cooked meal doesn't change any more.
    var eaters: Set<UUID>?
    var isCooked = false
    /// When it is ready is the same for all dishes of a meal; who cooks isn't.
    var timing = MealTiming()

    var isShared: Bool { dish == 0 }
    /// What the recipe is for. Nil only for a dish nobody has said anything about.
    var planned: Int? { toCook ?? servings }
}

/// How many servings of a dish someone takes, ½ to 2 in quarters.
struct EaterPart: Equatable, Sendable {
    let person: UUID
    var size: Double
}

/// How much was really cooked.
struct CookedDish: Equatable, Sendable {
    enum Unit: String, CaseIterable, Sendable { case g, ml }

    struct Amount: Equatable, Sendable {
        static let range = 1...50_000

        var value: Int
        var unit: Unit
    }

    static let servingsRange = 1...100

    /// Of the whole dish, without the pot.
    var amount: Amount?
    /// Nil: as many as planned.
    var servings: Int?

    var isEmpty: Bool { self == CookedDish() }
}

/// Something else for some of the people at a meal, that the AI plans with the shared dish.
struct OwnWish: Equatable, Sendable {
    var people: Set<UUID>
    /// What they would like, in words.
    var wish: String?
}

/// A meal to plan, and what the person sees there now.
struct MealSlot: Equatable, Sendable {
    let place: MealPlace
    /// All its dishes. Empty when the place looks empty.
    let replaces: [PlannedMeal.ID]
    let leftOut: Set<UUID>
    let own: [OwnWish]

    /// Whoever is left out has no own dish either: the server refuses someone in both.
    init(_ place: MealPlace, replaces: [PlannedMeal.ID] = [], leftOut: Set<UUID> = [], own: [OwnWish] = []) {
        (self.place, self.replaces, self.leftOut) = (place, replaces, leftOut)
        self.own = own.map { OwnWish(people: $0.people.subtracting(leftOut), wish: $0.wish) }.filter { !$0.people.isEmpty }
    }
}

extension Set<UUID> {
    /// Everyone here who wasn't left out. Nil, for everyone, when that is all of them, when nobody would be left, and
    /// as long as the household isn't known.
    func without(_ away: Set<UUID>) -> Set<UUID>? {
        let here = subtracting(away)
        return here.isEmpty || here == self ? nil : here
    }
}

/// What the AI gets. The same people are left out of all its meals.
struct PlanRequest: Equatable, Sendable {
    /// The server takes no more.
    static let maxReplaced = 100

    let slots: [MealSlot]
    var leftOut: Set<UUID> { slots.first?.leftOut ?? [] }
    let preferFavourites: Bool
    /// A wish in words, such as the food to use.
    let wish: String?
    /// Recipes that shouldn't come back, though they may have left the plan already.
    var replaced: [RecipeVariant.ID] = []
}

/// What became of the meals asked for.
struct PlanResult: Equatable, Sendable {
    var planned: [MealPlace] = []
    /// Someone else changed these meanwhile, and theirs stay.
    var kept: [MealPlace] = []
    /// Cooked already, so they stay.
    var cooked: [MealPlace] = []
    var blocked: [BlockedMeal] = []
    /// The AI left out a dish of theirs, or didn't finish it, so nothing of the meal is saved.
    var failed: [MealPlace] = []
    /// More dishes than fit in one request.
    var tooMany: [MealPlace] = []

    static func += (all: inout PlanResult, more: PlanResult) {
        all.planned += more.planned
        all.kept += more.kept
        all.cooked += more.cooked
        all.blocked += more.blocked
        all.failed += more.failed
        all.tooMany += more.tooMany
    }
}

/// A meal that would break an allergy, or where nobody can be sure, so it isn't in the plan.
struct BlockedMeal: Equatable, Sendable, Identifiable {
    /// A dish that is in the way, checked for those who would eat it.
    struct Dish: Equatable, Sendable {
        let title: String
        let checks: [MemberCheck]
        let eaters: [UUID]
    }

    let place: MealPlace
    /// Never empty.
    let dishes: [Dish]
    /// Who was left out when it was asked for. Whoever joined since wasn't.
    var away: Set<UUID> = []
    /// Who was to have something else.
    var own: [OwnWish] = []

    var id: MealPlace { place }
}

/// Meals that were asked for and aren't planned, for no reason of anyone's.
struct UnplannedMeals: Equatable, Sendable, Identifiable {
    enum Reason: Equatable, Sendable {
        case failed, tooMany
        /// The AI won't plan them.
        case refused
    }

    let reason: Reason
    var slots: [MealSlot]
    /// What was to be used there.
    var foods: [String] = []

    var id: Reason { reason }
}

/// A dish the person picked for a meal, or one that is there already.
struct DishChoice: Equatable, Sendable {
    enum Food: Equatable, Sendable {
        case recipe(RecipeVariant.ID)
        /// As it is in the plan. The only way to keep a cooked one.
        case stays(PlannedMeal.ID)
    }

    var food: Food
    /// Only a number that someone chose. Nil keeps those of one that stays, and is worked out for a recipe.
    var servings: Int?
    /// Whom an own dish is for. Nil on the shared one, and for the people of one that stays.
    var people: Set<UUID>?
    /// Nil keeps the cook, .some(nil) is anyone.
    var cook: UUID??
}

/// What the person picked for a meal: all its dishes. What isn't in it goes.
struct MealChoice: Equatable, Sendable {
    /// Its `own` isn't used: that is for the AI.
    let slot: MealSlot
    var shared: DishChoice
    var own: [DishChoice] = []
    /// Nil keeps that of the meal it replaces.
    var ready: ReadyTime?
}

extension MealChoice {
    /// One recipe for everyone at the meal.
    init(slot: MealSlot, variantID: RecipeVariant.ID, servings: Int?, timing: MealTiming? = nil) {
        self.init(
            slot: slot, shared: DishChoice(food: .recipe(variantID), servings: servings, cook: timing.map(\.cook)), ready: timing?.ready)
    }
}

/// What became of the meals picked by hand. Those in neither were changed by someone else, and theirs stay.
struct SavedChoices: Equatable, Sendable {
    struct Dish: Equatable, Sendable {
        let id: PlannedMeal.ID
        let dish: Int
        let variantID: RecipeVariant.ID?
    }

    /// All dishes that are there now.
    var dishes: [MealPlace: [Dish]] = [:]
    /// Cooked already, so they stay.
    var cooked: Set<MealPlace> = []
}

/// How the person plans, remembered on this phone.
struct PlanSetup: Codable, Equatable, Sendable {
    static let daysRange = 1...7

    var days = 3
    var preferFavourites = false
    /// By weekday, 1 (Sunday) to 7: a Saturday has a breakfast that a Monday hasn't.
    private var meals: [Int: Set<Meal>] = [:]

    private static let usual: Set<Meal> = [.lunch, .dinner]

    func has(_ place: MealPlace) -> Bool { meals[place.day.weekday, default: Self.usual].contains(place.meal) }

    mutating func toggle(_ place: MealPlace) {
        meals[place.day.weekday, default: Self.usual].formSymmetricDifference([place.meal])
    }

    func daysShown(from today: Day) -> [Day] { (0..<days).map { today.adding(days: $0) } }

    /// The ticked meals that can still be planned: not over, and not in the plan.
    func places(from today: Day, now: Date, taken: Set<MealPlace> = []) -> [MealPlace] {
        daysShown(from: today).flatMap { day in
            Meal.planned.map { MealPlace(day: day, meal: $0) }.filter { place in
                has(place) && !taken.contains(place) && !(day == today && place.meal.isOver(at: now))
            }
        }
    }
}

extension Day {
    /// 1 (Sunday) to 7, the same whatever the phone's region says.
    var weekday: Int { Calendar(identifier: .gregorian).component(.weekday, from: date) }
}
