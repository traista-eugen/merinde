import Foundation

/// What the app needs from the server for recipes. `APIRecipeService` is the real one;
/// tests use a fake.
protocol RecipeService: AIService {
    /// The household's recipes, each with its variants and their current versions.
    func recipes() async throws -> [Recipe]
    /// Writes a recipe and saves it as "Original", version 1, unless it conflicts with an allergy.
    /// Asked again with the same call it gives the same recipe, never a second one.
    func generate(_ request: RecipeRequest, _ call: AICall) async throws -> GeneratedRecipe
    /// Applies a change and saves the result as the variant's next version, unless it breaks an allergy.
    /// Throws `AIFailure.changed` when someone saved a newer version than the one on screen.
    func edit(_ request: RecipeEditRequest, _ call: AICall) async throws -> RecipeEditResult
    /// Makes a variant of the one on screen and saves it at version 1, with the same refusals as `edit`.
    func makeVariant(_ request: RecipeEditRequest, _ call: AICall) async throws -> NewVariantResult
    /// Has the AI add the times of the steps to a version without any, which stays the same version otherwise.
    /// Throws `AIFailure.changed` when there is a newer one. The answer can be older than what is there by now.
    func addStepTimes(to variant: RecipeVariant.ID, version: Int, _ call: AICall) async throws -> RecipeVersion
    /// Has the AI estimate foods of these versions that nobody asked about yet, and gives the versions' numbers with them.
    /// The versions stay as they are. The same call needs the same versions.
    func nutrition(of versions: [RecipeVersion.ID], _ call: AICall) async throws -> NutritionAnswer
    func rename(variant id: RecipeVariant.ID, to name: String) async throws
    func setFavourite(_ isFavourite: Bool, variant id: RecipeVariant.ID) async throws
    /// Its versions go too. Meals planned with it stay in the plan, without a recipe.
    func delete(variant id: RecipeVariant.ID) async throws
    func delete(recipe id: UUID) async throws
    /// A variant's versions, newest first.
    func versions(of variant: RecipeVariant.ID) async throws -> [RecipeVersion]
    /// Saves an older version's content again as the variant's newest version. History only grows.
    /// Refused as `changed` when `current` isn't the newest one any more.
    func restore(_ version: RecipeVersion.ID, in variant: RecipeVariant.ID, over current: RecipeVersion.ID) async throws -> RecipeVersion
    func pantrySummary(today: Day) async throws -> PantrySummary
}

/// What to say when a recipe couldn't be written.
extension AIFailure {
    var title: String {
        switch self {
        case .unusableAnswer: String(localized: "That didn't come out right")
        default: String(localized: "Couldn't write this recipe")
        }
    }

    var explanation: String {
        switch self {
        case .offline: String(localized: "Needs internet. Check your connection and try again.")
        case .interrupted: String(localized: "The connection dropped. Try again: nothing is done twice.")
        case .unavailable, .changed: String(localized: "Merinde can't write recipes right now. Try again in a moment.")
        case .busy: Self.busyExplanation
        case .unusableAnswer: String(localized: "Merinde couldn't read the recipe it got back.")
        case .refused: String(localized: "Merinde couldn't use this request. Edit it and try again.")
        case .signedOut: String(localized: "Your sign-in or household has changed. Sign out and in again.")
        }
    }
}
