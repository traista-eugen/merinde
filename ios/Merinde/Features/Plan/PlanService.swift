import Foundation

/// What the app needs from the server for the meal plan. `APIPlanService` is the real one;
/// tests use a fake.
protocol PlanService: AIService {
    func meals(from day: Day) async throws -> [PlannedMeal]
    /// Plans the asked meals with saved or new recipes and leaves the others alone. A meal that breaks an
    /// allergy isn't saved. Asked again with the same call it gives the same answer and plans nothing twice.
    func plan(_ request: PlanRequest, _ call: AICall) async throws -> PlanResult
    /// Puts saved recipes in the plan. Returns the new meals, without those someone else changed meanwhile.
    func set(_ choices: [MealChoice]) async throws -> [MealPlace: PlannedMeal.ID]
    func remove(_ ids: [PlannedMeal.ID]) async throws
    func setCooked(_ isCooked: Bool, _ id: PlannedMeal.ID) async throws
}
