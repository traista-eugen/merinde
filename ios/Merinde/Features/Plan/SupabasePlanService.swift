import Foundation
import Supabase

/// The plan through `meal-plan` and `plan_meals`; reads and removals go straight to the table, where Row Level
/// Security shows only the household's own.
struct SupabasePlanService: PlanService {
    private let client: SupabaseClient

    init(client: SupabaseClient) {
        self.client = client
    }

    func meals(from day: Day) async throws -> [PlannedMeal] {
        let rows: [PlannedMealRow] = try await client.from("meal_plan_entry")
            .select("id, planned_on, meal, recipe_variant_id, servings, eaters, cooked_at")
            .gte("planned_on", value: day.iso)
            .order("planned_on").execute().value
        return rows.map(\.planned)
    }

    func plan(_ request: PlanRequest, today: Day, language: String) async throws -> PlanResult {
        do {
            let reply: PlanReply = try await client.functions.invoke(
                "meal-plan", options: FunctionInvokeOptions(body: PlanBody(request, today: today, language: language)))
            return reply.result
        } catch let FunctionsError.httpError(status, data) {
            let code = (try? JSONDecoder().decode(FunctionErrorBody.self, from: data))?.error
            throw AIFailure(status: status, code: code)
        } catch is DecodingError {
            throw AIFailure.unusableAnswer
        }
    }

    func set(_ choices: [MealChoice], household: UUID) async throws -> [MealPlace] {
        let rows: [PlanChoiceRow] = try await client
            .rpc("plan_meals", params: PlanChoicesBody(p_household_id: household, meals: choices.map(PlanChoicesBody.Choice.init)))
            .execute().value
        return rows.filter(\.planned).map { MealPlace(day: $0.planned_on, meal: $0.meal) }
    }

    func remove(_ ids: [PlannedMeal.ID]) async throws {
        try await client.from("meal_plan_entry").delete().in("id", values: ids).execute()
    }

    func setCooked(_ isCooked: Bool, _ id: PlannedMeal.ID) async throws {
        try await client.from("meal_plan_entry").update(["cooked_at": isCooked ? Date().ISO8601Format() : nil])
            .eq("id", value: id).execute()
    }
}

struct PlannedMealRow: Decodable {
    let id: UUID
    let planned_on: Day
    let meal: Meal
    let recipe_variant_id: UUID?
    let servings: Int?
    let eaters: [UUID]?
    let cooked_at: String?

    var planned: PlannedMeal {
        PlannedMeal(
            id: id, place: MealPlace(day: planned_on, meal: meal), variantID: recipe_variant_id, servings: servings,
            eaters: eaters.map(Set.init), isCooked: cooked_at != nil)
    }
}

struct PlanBody: Encodable {
    struct Slot: Encodable {
        let date: Day
        let meal: Meal
        let replaces: String?

        enum CodingKeys: String, CodingKey { case date, meal, replaces }

        /// `replaces` is always there, also as null.
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(date, forKey: .date)
            try container.encode(meal, forKey: .meal)
            try container.encode(replaces, forKey: .replaces)
        }
    }

    let meals: [Slot]
    let locale: String
    let eaters: [String]?
    let preferFavourites: Bool
    let request: String?
    let today: Day

    init(_ request: PlanRequest, today: Day, language: String) {
        meals = request.slots.map { Slot(date: $0.place.day, meal: $0.place.meal, replaces: $0.replaces?.uuidString.lowercased()) }
        locale = language
        // Lower case, as in `GenerateBody`.
        eaters = request.eaters.map { $0.map { $0.uuidString.lowercased() }.sorted() }
        preferFavourites = request.preferFavourites
        self.request = request.wish
        self.today = today
    }
}

struct PlanReply: Decodable {
    struct Place: Decodable {
        let date: Day
        let meal: Meal

        var place: MealPlace { MealPlace(day: date, meal: meal) }
    }

    struct Blocked: Decodable {
        let date: Day
        let meal: Meal
        let title: String
        let allergyConflicts: [AllergyConflict]
    }

    let planned: [Place]
    let kept: [Place]
    let blocked: [Blocked]
    let eaters: [Eater]

    var result: PlanResult {
        PlanResult(
            planned: planned.map(\.place), kept: kept.map(\.place),
            blocked: blocked.map {
                BlockedMeal(place: MealPlace(day: $0.date, meal: $0.meal), title: $0.title, conflicts: $0.allergyConflicts, eaters: eaters)
            })
    }
}

struct PlanChoiceRow: Decodable {
    let planned_on: Day
    let meal: Meal
    let planned: Bool
}

struct PlanChoicesBody: Encodable {
    struct Choice: Encodable {
        let planned_on: Day
        let meal: Meal
        let servings: Int
        let eaters: [UUID]?
        let replaces: UUID?
        let variant_id: UUID

        enum CodingKeys: String, CodingKey { case planned_on, meal, servings, eaters, replaces, variant_id }

        init(_ choice: MealChoice) {
            planned_on = choice.slot.place.day
            meal = choice.slot.place.meal
            servings = choice.servings
            eaters = choice.slot.eaters.map(Array.init)
            replaces = choice.slot.replaces
            variant_id = choice.variantID
        }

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

    let p_household_id: UUID
    let meals: [Choice]
}
