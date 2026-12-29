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

    func plan(_ request: PlanRequest, _ call: AICall) async throws -> PlanResult {
        try await Task.sleep(for: delay)
        let outcome = UserDefaults.standard.string(forKey: "samplePlan")
        if outcome == "fail" { throw AIFailure.interrupted }
        var result = PlanResult()
        let people = PreviewHouseholdService.sample.members.filter { !request.leftOut.contains($0.userID) }.count
        for (index, slot) in request.slots.enumerated() {
            if outcome == "someone", index == 0 {
                result.kept.append(slot.place)
                continue
            }
            if outcome == "nuts", !request.leftOut.contains(PreviewRecipeService.mihai), index == request.slots.count - 1 {
                result.blocked.append(
                    BlockedMeal(
                        place: slot.place, title: call.language == "ro" ? "Prăjitură cu nuci" : "Walnut cake",
                        checks: [MemberCheck(userID: PreviewRecipeService.mihai, conflicts: [
                            AllergyConflict(allergy: "nuts", allergen: "nuts", ingredient: 0, step: nil, text: call.language == "ro" ? "nuci" : "walnuts"),
                        ])],
                        eaters: PreviewHouseholdService.sample.members.map(\.userID).filter { !request.leftOut.contains($0) }))
                continue
            }
            let variant = await recipes.nextForPlan()
            put(slot, variant, people)
            result.planned.append(slot.place)
        }
        return result
    }

    func stop(_ call: AICall) async throws -> Bool { true }

    private func put(_ slot: MealSlot, _ variant: RecipeVariant.ID, _ servings: Int, _ timing: MealTiming? = nil) {
        let timing = timing ?? saved.first { $0.place == slot.place }?.timing ?? MealTiming(cook: PreviewHouseholdService.me)
        saved.removeAll { $0.place == slot.place }
        saved.append(PlannedMeal(id: UUID(), place: slot.place, variantID: variant, servings: servings, leftOut: slot.leftOut, timing: timing))
    }

    func set(_ choices: [MealChoice]) async throws -> SavedChoices {
        try await Task.sleep(for: .milliseconds(300))
        for choice in choices { put(choice.slot, choice.variantID, choice.servings, choice.timing) }
        let places = Set(choices.map(\.slot.place))
        return saved.filter { places.contains($0.place) }.reduce(into: SavedChoices()) { $0.ids[$1.place] = $1.id }
    }

    func remove(_ ids: [PlannedMeal.ID]) async throws { saved.removeAll { ids.contains($0.id) } }

    func setTiming(_ change: TimingChange, _ id: PlannedMeal.ID) async throws {
        if let index = saved.firstIndex(where: { $0.id == id }) { saved[index].timing.apply(change) }
    }

    func setCooked(_ isCooked: Bool, _ id: PlannedMeal.ID) async throws {
        if let index = saved.firstIndex(where: { $0.id == id }) { saved[index].isCooked = isCooked }
    }
}
#endif
