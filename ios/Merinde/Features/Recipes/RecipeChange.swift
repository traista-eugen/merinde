import Foundation

/// What `recipe-edit` gets: a change to the version of a variant that is on screen.
struct RecipeEditRequest: Equatable, Sendable {
    let variantID: RecipeVariant.ID
    let version: Int
    let text: String
    /// The members eating; nil for everyone.
    let eaters: Set<UUID>?
}

/// What `recipe-edit` answered.
struct RecipeEditResult: Equatable, Sendable {
    /// Nil when the change would break an allergy: then nothing was saved.
    let version: RecipeVersion?
    let highlights: RecipeHighlights
    let eaters: [Eater]
    let conflicts: [AllergyConflict]
}

/// Positions of the ingredients and steps that an update changed.
struct RecipeHighlights: Codable, Equatable, Sendable {
    var ingredients: Set<Int> = []
    var steps: Set<Int> = []
}

/// A change the cook asked for on a saved recipe, from tapping Update until they ask for another or leave.
struct RecipeChange: Equatable, Identifiable {
    enum Status: Equatable {
        case running
        /// `before` is what Undo brings back.
        case updated(RecipeVersion, before: RecipeVersion, RecipeHighlights)
        /// It would break someone's allergy, so the recipe is as it was.
        case conflict([AllergyConflict], [Eater])
        case failed(AIFailure)
    }

    let id = UUID()
    let recipeID: Recipe.ID
    let variantID: RecipeVariant.ID
    let text: String
    var status: Status = .running

    static let maxLength = RecipeRequest.maxLength

    /// The text to keep in the field, so nothing typed is lost.
    var unfinishedText: String? {
        if case .updated = status { return nil }
        return text
    }
}

extension AIFailure {
    /// After a change that didn't work out.
    var changeExplanation: String {
        switch self {
        case .changed: String(localized: "Someone changed this recipe meanwhile. Look at it, then try again.")
        case .refused: String(localized: "Merinde couldn't use this request. Edit it and try again.")
        case .signedOut: String(localized: "Your sign-in or household has changed. Sign out and in again.")
        default: String(localized: "Couldn't update. Your recipe hasn't changed.")
        }
    }
}
