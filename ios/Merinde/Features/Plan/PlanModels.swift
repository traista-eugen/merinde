import Foundation

enum Meal: String, Codable, CaseIterable, Comparable, Sendable {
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

/// A meal in the household's plan. A change to it always makes a new one, so `id` says which one was seen.
struct PlannedMeal: Identifiable, Equatable, Sendable {
    let id: UUID
    let place: MealPlace
    /// Nil when its recipe was deleted.
    let variantID: RecipeVariant.ID?
    let servings: Int?
    /// Nil for everyone.
    let eaters: Set<UUID>?
    var isCooked = false
}

/// A meal to plan, and what the person sees there now.
struct MealSlot: Equatable, Sendable {
    let place: MealPlace
    let replaces: PlannedMeal.ID?
    let eaters: Set<UUID>?

    init(_ place: MealPlace, replaces: PlannedMeal.ID? = nil, eaters: Set<UUID>? = nil) {
        (self.place, self.replaces, self.eaters) = (place, replaces, eaters)
    }
}

extension Set<UUID> {
    /// Of the people who eat, those still in the household: the server refuses anyone else. Nil, for everyone, when
    /// nobody is left. All of them as long as the household isn't known.
    func still(in members: Set<UUID>) -> Set<UUID>? {
        guard !members.isEmpty else { return self }
        let here = intersection(members)
        return here.isEmpty ? nil : here
    }

    /// Everyone here who wasn't left out. Nil, for everyone, when that is all of them, when nobody would be left, and
    /// as long as the household isn't known.
    func without(_ away: Set<UUID>) -> Set<UUID>? {
        let here = subtracting(away)
        return here.isEmpty || here == self ? nil : here
    }
}

/// What the AI gets. All its meals are for the same people.
struct PlanRequest: Equatable, Sendable {
    let slots: [MealSlot]
    var eaters: Set<UUID>? { slots.first?.eaters }
    let preferFavourites: Bool
    /// A wish in words, such as the food to use.
    let wish: String?

    func with(eaters: Set<UUID>?) -> PlanRequest {
        PlanRequest(slots: slots.map { MealSlot($0.place, replaces: $0.replaces, eaters: eaters) }, preferFavourites: preferFavourites, wish: wish)
    }
}

/// What became of the meals asked for.
struct PlanResult: Equatable, Sendable {
    var planned: [MealPlace] = []
    /// Someone else changed these meanwhile, and theirs stay.
    var kept: [MealPlace] = []
    /// Cooked already, so they stay.
    var cooked: [MealPlace] = []
    var blocked: [BlockedMeal] = []
}

/// A meal that would break an allergy, so it isn't in the plan.
struct BlockedMeal: Equatable, Sendable, Identifiable {
    let place: MealPlace
    let title: String
    let checks: [MemberCheck]
    let eaters: [UUID]
    /// Who was left out when it was asked for. Whoever joined since wasn't.
    var away: Set<UUID> = []

    var id: MealPlace { place }
}

/// A recipe the person picked for a meal.
struct MealChoice: Equatable, Sendable {
    let slot: MealSlot
    let variantID: RecipeVariant.ID
    let servings: Int
}

/// What became of the meals picked by hand. Those in neither were changed by someone else, and theirs stay.
struct SavedChoices: Equatable, Sendable {
    var ids: [MealPlace: PlannedMeal.ID] = [:]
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
