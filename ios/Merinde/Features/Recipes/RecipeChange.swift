import Foundation

/// What `recipe-edit` and `recipe-variant` get: a change to the version of a variant that is on screen.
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

/// What `recipe-variant` answered.
struct NewVariantResult: Equatable, Sendable {
    /// Nil when it would break an allergy: then nothing was saved.
    let variant: RecipeVariant?
    let eaters: [Eater]
    let conflicts: [AllergyConflict]
}

/// Positions of the ingredients and steps that an update changed.
struct RecipeHighlights: Codable, Equatable, Sendable {
    var ingredients: Set<Int> = []
    var steps: Set<Int> = []
}

/// A change the cook asked for on a saved recipe, from tapping Update or New variant until they ask for another or leave.
struct RecipeChange: Equatable, Identifiable {
    enum Kind: Equatable {
        /// The next version of the same variant.
        case update
        /// A new variant next to it.
        case variant
    }

    enum Status: Equatable {
        case running
        /// `before` is what Undo brings back.
        case updated(RecipeVersion, before: RecipeVersion, RecipeHighlights)
        case added(RecipeVariant)
        /// It would break someone's allergy, so the recipe is as it was.
        case conflict([AllergyConflict], [Eater])
        case failed(AIFailure)
    }

    let id = UUID()
    let recipeID: Recipe.ID
    /// The variant it is asked of.
    let variantID: RecipeVariant.ID
    let kind: Kind
    let text: String
    var status: Status = .running

    static let maxLength = RecipeRequest.maxLength

    /// Made from this variant, or made it.
    func isAbout(_ variant: RecipeVariant.ID) -> Bool {
        if case .added(let new) = status, new.id == variant { return true }
        return variantID == variant
    }

    /// The text to keep in the field, so nothing typed is lost.
    var unfinishedText: String? {
        switch status {
        case .updated, .added: nil
        case .running, .conflict, .failed: text
        }
    }
}

extension AIFailure {
    /// After a change that didn't work out.
    func explanation(of kind: RecipeChange.Kind) -> String {
        switch self {
        case .changed: String(localized: "Someone changed this recipe meanwhile. Look at it, then try again.")
        case .refused: String(localized: "Merinde couldn't use this request. Edit it and try again.")
        case .signedOut: String(localized: "Your sign-in or household has changed. Sign out and in again.")
        default:
            kind == .update
                ? String(localized: "Couldn't update. Your recipe hasn't changed.")
                : String(localized: "Couldn't make the variant. Your recipe hasn't changed.")
        }
    }
}
