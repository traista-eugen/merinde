import Foundation

extension HouseholdModel {
    /// Tells the recipes and the plan who is in the household, so that both ask for the same people.
    func connect(_ recipes: RecipesModel, _ plan: PlanModel) {
        recipes.members = { self.household?.memberIDs ?? [] }
        recipes.allergies = { self.storedAllergies }
        onMembersLeft = { recipes.membersLeft($0) }
        plan.members = { recipes.knownPeople }
        plan.gone = { recipes.gone }
        plan.reloadMembers = { try await self.read() }
    }
}
