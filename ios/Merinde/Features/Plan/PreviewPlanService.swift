#if DEBUG
import Foundation

/// A made-up plan for SwiftUI previews and sample mode (`SampleMode`). The launch argument `-samplePlan` picks
/// the outcome: `fail`, `nuts` (the last meal breaks Mihai's allergy) or `someone` (changed the first meal).
/// Debug builds only.
actor PreviewPlanService: PlanService {
    private var saved: [PlannedMeal] = []
    private let recipes: PreviewRecipeService
    private let delay: Duration

    init(recipes: PreviewRecipeService, delay: Duration = .seconds(3)) {
        self.recipes = recipes
        self.delay = delay
    }

    func meals(from day: Day) async throws -> [PlannedMeal] { saved.filter { $0.place.day >= day } }

    func plan(_ request: PlanRequest, today: Day, language: String) async throws -> PlanResult {
        try await Task.sleep(for: delay)
        let outcome = UserDefaults.standard.string(forKey: "samplePlan")
        if outcome == "fail" { throw AIFailure.interrupted }
        var result = PlanResult()
        let people = request.eaters?.count ?? PreviewHouseholdService.sample.members.count
        for (index, slot) in request.slots.enumerated() {
            if outcome == "someone", index == 0 {
                result.kept.append(slot.place)
                continue
            }
            if outcome == "nuts", request.eaters == nil, index == request.slots.count - 1 {
                result.blocked.append(
                    BlockedMeal(
                        place: slot.place, title: language == "ro" ? "Prăjitură cu nuci" : "Walnut cake",
                        conflicts: [AllergyConflict(person: "Mihai", allergy: "nuts", allergen: "nuts", ingredient: language == "ro" ? "nuci" : "walnuts", foundBy: ["tag"])],
                        eaters: PreviewHouseholdService.sample.members.map { Eater(userID: $0.userID, name: $0.displayName ?? "") }))
                continue
            }
            let variant = await recipes.nextForPlan()
            put(slot, variant, people)
            result.planned.append(slot.place)
        }
        return result
    }

    private func put(_ slot: MealSlot, _ variant: RecipeVariant.ID, _ servings: Int) {
        saved.removeAll { $0.place == slot.place }
        saved.append(PlannedMeal(id: UUID(), place: slot.place, variantID: variant, servings: servings, eaters: slot.eaters))
    }

    func set(_ choices: [MealChoice], household: UUID) async throws -> [MealPlace] {
        try await Task.sleep(for: .milliseconds(300))
        for choice in choices { put(choice.slot, choice.variantID, choice.servings) }
        return choices.map(\.slot.place)
    }

    func remove(_ ids: [PlannedMeal.ID]) async throws { saved.removeAll { ids.contains($0.id) } }

    func setCooked(_ isCooked: Bool, _ id: PlannedMeal.ID) async throws {
        if let index = saved.firstIndex(where: { $0.id == id }) { saved[index].isCooked = isCooked }
    }
}
#endif
