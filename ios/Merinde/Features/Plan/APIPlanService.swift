import Foundation

/// The plan on our server ([addresses](../../../../docs/api.md#meal-plan)).
struct APIPlanService: PlanService {
    let client: APIClient

    /// This app shows every dish of a meal. An older one, which doesn't, gets no plan that has several and can't change such
    /// a meal.
    private let showsDishes = [URLQueryItem(name: "dishes", value: "all")]

    func meals(from day: Day) async throws -> [PlannedMeal] {
        struct Reply: Decodable { let meals: [PlannedMealRow] }
        let reply: Reply = try await client.call(.get, "v1/plan", query: [URLQueryItem(name: "from", value: day.iso)] + showsDishes)
        return reply.meals.map(\.planned)
    }

    func plan(_ request: PlanRequest, _ call: AICall) async throws -> PlanResult {
        let reply: PlanReply = try await client.ask("v1/ai/plan", call, PlanBody(request))
        return reply.result
    }

    func stop(_ call: AICall) async throws -> Bool { try await client.stop(call) }

    func set(_ choices: [MealChoice]) async throws -> SavedChoices {
        struct Reply: Decodable { let meals: [SavedChoiceRow] }
        let reply: Reply = try await client.call(.post, "v1/plan", body: ["meals": choices.map(MealChoiceBody.init)])
        return reply.meals.reduce(into: SavedChoices()) { done, row in
            let place = MealPlace(day: row.planned_on, meal: row.meal)
            if row.planned, let id = row.id {
                done.dishes[place, default: []].append(SavedChoices.Dish(id: id, dish: row.dish ?? 0, variantID: row.variant_id))
            } else if row.kept == "cooked" {
                done.cooked.insert(place)
            }
        }
    }

    func remove(_ ids: [PlannedMeal.ID]) async throws {
        try await client.run(.post, "v1/plan/remove", query: showsDishes, body: ["ids": ids])
    }

    func setTiming(_ change: TimingChange, _ id: PlannedMeal.ID) async throws {
        let _: PlannedMealRow = try await client.call(
            .patch, "v1/plan/\(id)", query: showsDishes, body: TimingBody(ready: change.ready, cook: change.cook, sendsCook: change.cook != nil))
    }

    func setCooked(_ isCooked: Bool, _ cooked: CookedDish, _ id: PlannedMeal.ID) async throws -> PlannedMeal {
        try await change(id, CookedBody(isCooked: isCooked, amount: cooked.amount, sendsAmount: cooked.amount != nil, servings: cooked.servings))
    }

    func setAmount(_ amount: CookedDish.Amount?, servings: Int?, _ id: PlannedMeal.ID) async throws -> PlannedMeal {
        try await change(id, CookedBody(isCooked: nil, amount: amount, sendsAmount: true, servings: servings))
    }

    private func change(_ id: PlannedMeal.ID, _ body: CookedBody) async throws -> PlannedMeal {
        let row: PlannedMealRow = try await client.call(.patch, "v1/plan/\(id)", query: showsDishes, body: body)
        return row.planned
    }

    func setPart(_ size: Double?, _ id: PlannedMeal.ID) async throws -> PlannedMeal {
        let row: PlannedMealRow = try await client.call(.put, "v1/plan/\(id)/part", body: ["part": size])
        return row.planned
    }
}

struct PlannedMealRow: Decodable {
    struct Part: Decodable {
        let user_id: UUID
        let part: Double
    }

    let id: UUID
    let planned_on: Day
    let meal: Meal
    let dish: Int
    let variant_id: UUID?
    /// Nil when nobody chose a number; `to_cook` is then worked out from who eats how much.
    let servings: Int?
    let to_cook: Int?
    let parts: [Part]?
    let cooked_amount: Int?
    let cooked_unit: String?
    let cooked_servings: Int?
    let left_out: [UUID]
    /// Nil for the shared dish.
    let for_people: [UUID]?
    /// Nil for everyone.
    let eaters: [UUID]?
    let cooked_at: Date?
    /// Nil for the household's usual time.
    let ready_at: TimeOfDay?
    let no_ready_time: Bool
    /// Nil for anyone.
    let cook_id: UUID?

    private var timing: MealTiming {
        MealTiming(ready: no_ready_time ? .never : ready_at.map(ReadyTime.at) ?? .usual, cook: cook_id)
    }

    /// Nothing without a unit this app knows.
    private var cooked: CookedDish {
        let unit = cooked_unit.flatMap(CookedDish.Unit.init)
        return CookedDish(amount: cooked_amount.flatMap { value in unit.map { CookedDish.Amount(value: value, unit: $0) } }, servings: cooked_servings)
    }

    var planned: PlannedMeal {
        PlannedMeal(
            id: id, place: MealPlace(day: planned_on, meal: meal), dish: dish, forPeople: for_people.map(Set.init), variantID: variant_id,
            servings: servings, toCook: to_cook, parts: (parts ?? []).map { EaterPart(person: $0.user_id, size: $0.part) }, cooked: cooked, leftOut: Set(left_out), eaters: eaters.map(Set.init), isCooked: cooked_at != nil, timing: timing)
    }
}

struct SavedChoiceRow: Decodable {
    let planned_on: Day
    let meal: Meal
    /// Not for one that stays.
    let dish: Int?
    let planned: Bool
    /// changed or cooked.
    let kept: String?
    /// Of the dish that is there now.
    let id: UUID?
    let variant_id: UUID?
}

/// When a meal should be ready and who cooks it. Only what is said changes.
private struct TimingBody: Encodable {
    let ready: ReadyTime?
    let cook: UUID?
    let sendsCook: Bool

    enum CodingKeys: CodingKey { case ready_at, no_ready_time, cook_id }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let ready {
            // Null is the usual time.
            try container.encode(ready.time(usual: nil), forKey: .ready_at)
            try container.encode(ready == .never, forKey: .no_ready_time)
        }
        if sendsCook { try container.encode(cook, forKey: .cook_id) }
    }
}

/// Whether a dish is cooked, and how much of it there is. Only what is said changes, and null takes the amount away.
private struct CookedBody: Encodable {
    let isCooked: Bool?
    let amount: CookedDish.Amount?
    let sendsAmount: Bool
    let servings: Int?

    enum CodingKeys: String, CodingKey {
        case isCooked = "cooked"
        case cooked_amount, cooked_unit, cooked_servings
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(isCooked, forKey: .isCooked)
        try container.encodeIfPresent(servings, forKey: .cooked_servings)
        guard sendsAmount else { return }
        try container.encode(amount?.value, forKey: .cooked_amount)
        try container.encode(amount?.unit.rawValue, forKey: .cooked_unit)
    }
}

struct MealChoiceBody: Encodable {
    /// A dish of it. Nothing is sent for what stays as it is.
    private struct Dish: Encodable {
        let choice: DishChoice

        enum CodingKeys: CodingKey { case id, variant_id, servings, for_people, cook_id }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch choice.food {
            case .recipe(let id): try container.encode(id, forKey: .variant_id)
            case .stays(let id): try container.encode(id, forKey: .id)
            }
            try container.encodeIfPresent(choice.servings, forKey: .servings)
            try container.encodeIfPresent(choice.people?.inOrder, forKey: .for_people)
            if case .some(let cook) = choice.cook { try container.encode(cook, forKey: .cook_id) }
        }
    }

    private let choice: MealChoice

    enum CodingKeys: CodingKey { case left_out, own_dishes }

    init(_ choice: MealChoice) { self.choice = choice }

    func encode(to encoder: Encoder) throws {
        try PlaceBody(slot: choice.slot).encode(to: encoder)
        try Dish(choice: choice.shared).encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(choice.slot.leftOut.inOrder, forKey: .left_out)
        if !choice.own.isEmpty { try container.encode(choice.own.map(Dish.init), forKey: .own_dishes) }
        if let ready = choice.ready { try TimingBody(ready: ready, cook: nil, sendsCook: false).encode(to: encoder) }
    }
}

/// Which meal, and what the phone shows there.
private struct PlaceBody: Encodable {
    let slot: MealSlot

    enum CodingKeys: CodingKey { case planned_on, meal, replaces }

    /// `replaces` is always there: null says that the place looks empty.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(slot.place.day, forKey: .planned_on)
        try container.encode(slot.place.meal, forKey: .meal)
        try container.encode(slot.replaces.isEmpty ? nil : slot.replaces, forKey: .replaces)
    }
}

private struct PlanBody: Encodable {
    struct Slot: Encodable {
        struct Own: Encodable {
            let for_people: [UUID]
            let request: String?
        }

        let slot: MealSlot

        enum CodingKeys: CodingKey { case own_dishes }

        func encode(to encoder: Encoder) throws {
            try PlaceBody(slot: slot).encode(to: encoder)
            guard !slot.own.isEmpty else { return }
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(slot.own.map { Own(for_people: $0.people.inOrder, request: $0.wish) }, forKey: .own_dishes)
        }
    }

    let meals: [Slot]
    let request: String?
    let prefer_favourites: Bool
    let left_out: [UUID]
    let replaced_variants: [UUID]?

    init(_ request: PlanRequest) {
        meals = request.slots.map(Slot.init)
        self.request = request.wish
        prefer_favourites = request.preferFavourites
        left_out = request.leftOut.inOrder
        replaced_variants = request.replaced.isEmpty ? nil : request.replaced
    }
}

private struct PlanReply: Decodable {
    struct Dish: Decodable {
        let title: String
        let eaters: [UUID]
        let checks: [MemberCheck]
    }

    struct Row: Decodable {
        let planned_on: Day
        let meal: Meal
        let planned: Bool
        /// changed, cooked, allergy, failed or too_many.
        let kept: String?
        let title: String?
        let checks: [MemberCheck]
        /// Only for a meal that was asked for with own dishes.
        let dishes: [Dish]?

        var place: MealPlace { MealPlace(day: planned_on, meal: meal) }

        /// The dish the server names, and any other that breaks an allergy. Each for those who would eat it: the others
        /// at the table have nothing to do with it.
        func inTheWay(_ everyone: [UUID]) -> [BlockedMeal.Dish] {
            let all = (dishes ?? []).map { BlockedMeal.Dish(title: $0.title, checks: $0.checks, eaters: $0.eaters) }
            let named = all.first { $0.title == title && $0.checks == checks }
                ?? BlockedMeal.Dish(title: title ?? "", checks: checks, eaters: dishes == nil ? everyone : checks.map(\.userID))
            return [named] + all.filter { $0 != named && $0.checks.contains { !$0.conflicts.isEmpty } }
        }
    }

    let meals: [Row]
    let eaters: [UUID]

    var result: PlanResult {
        let left = Dictionary(grouping: meals.filter { !$0.planned }, by: \.kept)
        let known = ["cooked", "allergy", "failed", "too_many"]
        func places(_ kept: String) -> [MealPlace] { left[kept, default: []].map(\.place) }
        return PlanResult(
            planned: meals.filter(\.planned).map(\.place),
            kept: meals.filter { !$0.planned && !known.contains($0.kept ?? "") }.map(\.place),
            cooked: places("cooked"),
            blocked: left["allergy", default: []].map { BlockedMeal(place: $0.place, dishes: $0.inTheWay(eaters)) },
            failed: places("failed"), tooMany: places("too_many"))
    }
}

extension Set<UUID> {
    /// Always the same, as a repeated request has to be.
    var inOrder: [UUID] { sorted { $0.uuidString < $1.uuidString } }
}
