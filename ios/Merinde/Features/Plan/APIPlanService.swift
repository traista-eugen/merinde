import Foundation

/// The plan on our server ([addresses](../../../../docs/api.md#meal-plan)).
struct APIPlanService: PlanService {
    let client: APIClient

    func meals(from day: Day) async throws -> [PlannedMeal] {
        struct Reply: Decodable { let meals: [PlannedMealRow] }
        let reply: Reply = try await client.call(.get, "v1/plan", query: [URLQueryItem(name: "from", value: day.iso)])
        return reply.meals.map(\.planned)
    }

    func plan(_ request: PlanRequest, today: Day, language: String) async throws -> PlanResult {
        throw AIFailure.unavailable // comes with the AI requests
    }

    func set(_ choices: [MealChoice]) async throws -> [MealPlace] {
        struct Reply: Decodable { let meals: [SavedChoiceRow] }
        let reply: Reply = try await client.call(.post, "v1/plan", body: ["meals": choices.map(MealChoiceBody.init)])
        return reply.meals.filter(\.planned).map { MealPlace(day: $0.planned_on, meal: $0.meal) }
    }

    func remove(_ ids: [PlannedMeal.ID]) async throws {
        try await client.run(.post, "v1/plan/remove", body: ["ids": ids])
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
    let eaters: [UUID]?
    let cooked_at: Date?

    var planned: PlannedMeal {
        PlannedMeal(
            id: id, place: MealPlace(day: planned_on, meal: meal), variantID: variant_id, servings: servings,
            eaters: eaters.map(Set.init), isCooked: cooked_at != nil)
    }
}

struct SavedChoiceRow: Decodable {
    let planned_on: Day
    let meal: Meal
    let planned: Bool
}

struct MealChoiceBody: Encodable {
    let planned_on: Day
    let meal: Meal
    let servings: Int
    /// Nil for everyone.
    let eaters: [UUID]?
    let replaces: UUID?
    let variant_id: UUID

    enum CodingKeys: CodingKey { case planned_on, meal, servings, eaters, replaces, variant_id }

    init(_ choice: MealChoice) {
        planned_on = choice.slot.place.day
        meal = choice.slot.place.meal
        servings = choice.servings
        eaters = choice.slot.eaters.map(Array.init)
        replaces = choice.slot.replaces
        variant_id = choice.variantID
    }

    /// `replaces` is always there: null says that the place looked empty.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(planned_on, forKey: .planned_on)
        try container.encode(meal, forKey: .meal)
        try container.encode(servings, forKey: .servings)
        try container.encode(eaters, forKey: .eaters)
        try container.encode(replaces, forKey: .replaces)
        try container.encode(variant_id, forKey: .variant_id)
    }
}
