import Foundation

extension HouseholdModel {
    /// Tells the recipes and the plan who is in the household, so that both ask for the same people.
    func connect(_ recipes: RecipesModel, _ plan: PlanModel) {
        recipes.portions = { self.household?.servings(for: $0) }
        onPortionsSaved = { await plan.load() }
        recipes.members = { self.household?.memberIDs ?? [] }
        recipes.allergies = { self.storedAllergies }
        onMembersChanged = { left, joined in
            if !left.isEmpty {
                recipes.membersLeft(left)
                plan.membersLeft()
            }
            recipes.membersJoined(joined)
            // Who eats a meal hangs on who is there: when the only one it was for has left, it is for everyone.
            Task { await plan.load() }
        }
        plan.members = { recipes.knownPeople }
        plan.gone = { recipes.gone }
        plan.usualTimes = { self.household?.mealTimes ?? [:] }
        plan.household = { self.household.map { ($0.id, $0.memberIDs) } }
        plan.reloadMembers = { try await self.read() }
        plan.reloadChecks = {
            let before = self.storedAllergies
            try await self.read()
            // Nil while the person's own are being saved: no check fits them yet.
            guard let now = self.storedAllergies else { throw AIFailure.unavailable }
            if now != before { recipes.allergiesChanged() }
            if recipes.mayBeOutdated {
                guard await recipes.load() else { throw AIFailure.unavailable }
            }
        }
    }
}
