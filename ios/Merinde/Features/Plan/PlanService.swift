import Foundation

/// What the app needs from the backend for the meal plan. `SupabasePlanService` is the real one;
/// tests use a fake.
protocol PlanService: Sendable {
    func meals(from day: Day) async throws -> [PlannedMeal]
    /// Plans the asked meals with saved or new recipes and leaves the others alone. A meal that breaks an
    /// allergy isn't saved. When this throws, nothing of the request was saved, unless the answer got lost.
    func plan(_ request: PlanRequest, today: Day, language: String) async throws -> PlanResult
    /// Puts saved recipes in the plan. Returns the places it did, without those someone else changed meanwhile.
    func set(_ choices: [MealChoice], household: UUID) async throws -> [MealPlace]
    func remove(_ ids: [PlannedMeal.ID]) async throws
    func setCooked(_ isCooked: Bool, _ id: PlannedMeal.ID) async throws
}
