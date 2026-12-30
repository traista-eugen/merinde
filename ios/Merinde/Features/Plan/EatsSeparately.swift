import Foundation

/// Who has something else when the AI plans, and at which meals, remembered on this phone
/// ([rules](../../../../docs/portions.md#6-separate-food-for-some-of-you)). Changing it never leaves someone in two groups, or
/// a meal with more own dishes than the server takes. Whoever is in none has the shared dish.
struct EatsSeparately: Codable, Equatable, Sendable {
    /// They have the same dish.
    struct Group: Codable, Equatable, Sendable {
        /// Whose dish it is, and then those who have the same as them.
        fileprivate(set) var people: [UUID]
        fileprivate(set) var meals: Set<Meal>
        /// What they would like, in words.
        fileprivate(set) var wish = ""

        var owner: UUID? { people.first }
    }

    /// The server's limit for a wish, in Unicode scalars.
    static let maxWish = 500

    private(set) var groups: [Group] = []

    func group(of person: UUID) -> Group? { groups.first { $0.people.contains(person) } }

    /// Whether they can have a dish of their own at this meal.
    func hasRoom(for person: UUID, at meal: Meal) -> Bool {
        groups.filter { $0.owner != person && $0.meals.contains(meal) }.count < MealTable.maxOwn
    }

    /// The meal to start with. Nil when others have all the own dishes there can be.
    func firstRoom(for person: UUID) -> Meal? { [.dinner, .lunch, .breakfast].first { hasRoom(for: person, at: $0) } }

    /// At dinner. Without room there, the same as someone who has.
    mutating func add(_ person: UUID) {
        guard group(of: person) == nil else { return }
        if !hasRoom(for: person, at: .dinner), let owner = groups.first(where: { $0.meals.contains(.dinner) })?.owner {
            join(person, owner)
        } else {
            giveOwn(person)
        }
    }

    /// Whoever had the same as them is back on the shared dish too: that is what they have now.
    mutating func remove(_ person: UUID) {
        groups.removeAll { $0.owner == person }
        leave([person])
    }

    /// Something of their own, instead of the same as someone else.
    mutating func giveOwn(_ person: UUID) {
        guard group(of: person)?.owner != person, let meal = firstRoom(for: person) else { return }
        leave([person])
        groups.append(Group(people: [person], meals: [meal]))
    }

    /// The same as `other`, at the same meals. Whoever had the same as this person comes along.
    mutating func join(_ person: UUID, _ other: UUID) {
        let people = groups.first { $0.owner == person }?.people ?? [person]
        guard !people.contains(other), let owner = group(of: other)?.owner else { return }
        leave(people)
        if let index = groups.firstIndex(where: { $0.owner == owner }) { groups[index].people += people }
    }

    mutating func toggle(_ meal: Meal, for owner: UUID) {
        guard let index = groups.firstIndex(where: { $0.owner == owner }) else { return }
        if groups[index].meals.remove(meal) == nil, hasRoom(for: owner, at: meal) { groups[index].meals.insert(meal) }
    }

    mutating func setWish(_ wish: String, for owner: UUID) {
        guard let index = groups.firstIndex(where: { $0.owner == owner }) else { return }
        groups[index].wish = String(String.UnicodeScalarView(wish.unicodeScalars.prefix(Self.maxWish)))
    }

    /// Without those who aren't in the household any more. Their dish goes with them. Someone who is alone has nobody to
    /// eat separately from, and the setup doesn't show this then.
    mutating func keep(_ members: Set<UUID>) {
        if members.count < 2 { groups = [] }
        groups.removeAll { group in group.owner.map { !members.contains($0) } ?? true }
        for index in groups.indices { groups[index].people.removeAll { !members.contains($0) } }
    }

    private mutating func leave(_ people: [UUID]) {
        for index in groups.indices { groups[index].people.removeAll(where: people.contains) }
        groups.removeAll(where: \.people.isEmpty)
    }

    /// The own dishes of a meal, for those of these people who have one.
    func own(at meal: Meal, for eating: Set<UUID>) -> [OwnWish] {
        groups.filter { $0.meals.contains(meal) }.compactMap { group in
            let people = Set(group.people).intersection(eating), wish = group.wish.trimmingCharacters(in: .whitespacesAndNewlines)
            return people.isEmpty ? nil : OwnWish(people: people, wish: wish.isEmpty ? nil : wish)
        }
    }
}

extension MealSlot {
    /// How many dishes the AI has to plan. An own one takes the place of a shared one that nobody would eat.
    func dishes(for members: Set<UUID>) -> Int {
        let eating = members.subtracting(leftOut), own = own.map { $0.people.intersection(eating) }.filter { !$0.isEmpty }
        let isForNobody = !own.isEmpty && eating.isSubset(of: own.reduce(into: Set()) { $0.formUnion($1) })
        return own.count + (isForNobody ? 0 : 1)
    }
}

/// Meals that are too many dishes for one request. The server plans the first days, as many as fit, and leaves the others.
struct TooManyDishes: Equatable, Sendable {
    static let limit = 28

    let left: [MealPlace]

    /// Nil when all of them fit.
    init?(_ slots: [MealSlot], for members: Set<UUID>) {
        var left: [MealPlace] = []
        // The same people are left out of all meals of a request.
        for leftOut in slots.map(\.leftOut).uniqued() {
            var dishes = 0
            let days = Dictionary(grouping: slots.filter { $0.leftOut == leftOut }, by: \.place.day)
            for day in days.keys.sorted() {
                dishes += days[day]!.reduce(0) { $0 + $1.dishes(for: members) }
                if dishes > Self.limit { left += days[day]!.map(\.place) }
            }
        }
        guard !left.isEmpty else { return nil }
        self.left = left.sorted()
    }
}
