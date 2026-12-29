import Foundation

/// The plan on our server ([addresses](../../../../docs/api.md#meal-plan)).
struct APIPlanService: PlanService {
    let client: APIClient

    func meals(from day: Day) async throws -> [PlannedMeal] {
        struct Reply: Decodable { let meals: [PlannedMealRow] }
        let reply: Reply = try await client.call(.get, "v1/plan", query: [URLQueryItem(name: "from", value: day.iso)])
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
            if row.planned { done.ids[place] = row.id } else if row.kept == "cooked" { done.cooked.insert(place) }
        }
    }

    func remove(_ ids: [PlannedMeal.ID]) async throws {
        try await client.run(.post, "v1/plan/remove", body: ["ids": ids])
    }

    func setTiming(_ change: TimingChange, _ id: PlannedMeal.ID) async throws {
        let _: PlannedMealRow = try await client.call(.patch, "v1/plan/\(id)", body: TimingBody(ready: change.ready, cook: change.cook, sendsCook: change.cook != nil))
    }

    func setCooked(_ isCooked: Bool, _ id: PlannedMeal.ID) async throws {
        let _: PlannedMealRow = try await client.call(.patch, "v1/plan/\(id)", body: ["cooked": isCooked])
    }
}

struct PlannedMealRow: Decodable {
    let id: UUID
    let planned_on: Day
    let meal: Meal
    let variant_id: UUID?
    let servings: Int?
    let left_out: [UUID]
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

    var planned: PlannedMeal {
        PlannedMeal(
            id: id, place: MealPlace(day: planned_on, meal: meal), variantID: variant_id, servings: servings,
            leftOut: Set(left_out), eaters: eaters.map(Set.init), isCooked: cooked_at != nil, timing: timing)
    }
}

struct SavedChoiceRow: Decodable {
    let planned_on: Day
    let meal: Meal
    let planned: Bool
    /// changed or cooked.
    let kept: String?
    /// Of the meal that is there now.
    let id: UUID?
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

struct MealChoiceBody: Encodable {
    let planned_on: Day
    let meal: Meal
    let servings: Int
    let left_out: [UUID]
    let replaces: UUID?
    let variant_id: UUID
    private let timing: TimingBody?

    enum CodingKeys: CodingKey { case planned_on, meal, servings, left_out, replaces, variant_id }

    init(_ choice: MealChoice) {
        planned_on = choice.slot.place.day
        meal = choice.slot.place.meal
        servings = choice.servings
        left_out = choice.slot.leftOut.inOrder
        replaces = choice.slot.replaces
        variant_id = choice.variantID
        timing = choice.timing.map { TimingBody(ready: $0.ready, cook: $0.cook, sendsCook: true) }
    }

    /// `replaces` is always there: null says that the place looked empty.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(planned_on, forKey: .planned_on)
        try container.encode(meal, forKey: .meal)
        try container.encode(servings, forKey: .servings)
        try container.encode(left_out, forKey: .left_out)
        try container.encode(replaces, forKey: .replaces)
        try container.encode(variant_id, forKey: .variant_id)
        try timing?.encode(to: encoder)
    }
}

private struct PlanBody: Encodable {
    struct Slot: Encodable {
        let slot: MealSlot

        enum CodingKeys: CodingKey { case planned_on, meal, replaces }

        /// `replaces` is always there, also as null.
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(slot.place.day, forKey: .planned_on)
            try container.encode(slot.place.meal, forKey: .meal)
            try container.encode(slot.replaces, forKey: .replaces)
        }
    }

    let meals: [Slot]
    let request: String?
    let prefer_favourites: Bool
    let left_out: [UUID]

    init(_ request: PlanRequest) {
        meals = request.slots.map(Slot.init)
        self.request = request.wish
        prefer_favourites = request.preferFavourites
        left_out = request.leftOut.inOrder
    }
}

private struct PlanReply: Decodable {
    struct Row: Decodable {
        let planned_on: Day
        let meal: Meal
        let planned: Bool
        /// changed, cooked or allergy.
        let kept: String?
        let title: String?
        let checks: [MemberCheck]

        var place: MealPlace { MealPlace(day: planned_on, meal: meal) }
    }

    let meals: [Row]
    let eaters: [UUID]

    var result: PlanResult {
        let left = meals.filter { !$0.planned }
        return PlanResult(
            planned: meals.filter(\.planned).map(\.place),
            kept: left.filter { $0.kept != "allergy" && $0.kept != "cooked" }.map(\.place),
            cooked: left.filter { $0.kept == "cooked" }.map(\.place),
            blocked: left.filter { $0.kept == "allergy" }.map {
                BlockedMeal(place: $0.place, title: $0.title ?? "", checks: $0.checks, eaters: eaters)
            })
    }
}

extension Set<UUID> {
    /// Always the same, as a repeated request has to be.
    var inOrder: [UUID] { sorted { $0.uuidString < $1.uuidString } }
}
