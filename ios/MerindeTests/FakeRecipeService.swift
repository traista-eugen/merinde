import Foundation
@testable import Merinde

/// Scripted stand-in for the backend's recipes.
final class FakeRecipeService: RecipeService, @unchecked Sendable {
    var saved: [Recipe] = []
    var loadError: Error?
    var deleteError: Error?
    var restoreError: Error?
    /// The answers to `generate`, in order; the last one repeats.
    var answers: [Result<GeneratedRecipe, Error>] = []
    /// Runs while a call is "waiting on the network", before it answers.
    var whileWaiting: (@Sendable () async throws -> Void)?
    private(set) var requests: [RecipeRequest] = []
    private(set) var deleted: [UUID] = []
    private(set) var restored: [(RecipeVersion.ID, over: RecipeVersion.ID)] = []

    func recipes() async throws -> [Recipe] {
        let answer = saved
        try await whileWaiting?()
        if let loadError { throw loadError }
        return answer
    }

    func generate(_ request: RecipeRequest, today: Day, language: String) async throws -> GeneratedRecipe {
        requests.append(request)
        try await whileWaiting?()
        return try (answers.count > 1 ? answers.removeFirst() : answers[0]).get()
    }

    /// The answers to `edit`, in order; the last one repeats.
    var edits: [Result<RecipeEditResult, Error>] = []
    private(set) var editRequests: [RecipeEditRequest] = []

    func edit(_ request: RecipeEditRequest, today: Day, language: String) async throws -> RecipeEditResult {
        editRequests.append(request)
        try await whileWaiting?()
        return try (edits.count > 1 ? edits.removeFirst() : edits[0]).get()
    }

    /// The answers to `makeVariant`, in order.
    var newVariants: [Result<NewVariantResult, Error>] = []
    private(set) var variantRequests: [RecipeEditRequest] = []
    var variantError: Error?
    private(set) var renamed: [String] = []
    private(set) var deletedVariants: [RecipeVariant.ID] = []

    func makeVariant(_ request: RecipeEditRequest, today: Day, language: String) async throws -> NewVariantResult {
        variantRequests.append(request)
        try await whileWaiting?()
        return try newVariants.removeFirst().get()
    }

    func rename(variant id: RecipeVariant.ID, to name: String) async throws {
        if let variantError { throw variantError }
        renamed.append(name)
    }

    func delete(variant id: RecipeVariant.ID) async throws {
        if let variantError { throw variantError }
        deletedVariants.append(id)
    }

    private(set) var favourites: [RecipeVariant.ID: Bool] = [:]

    func setFavourite(_ isFavourite: Bool, variant id: RecipeVariant.ID) async throws {
        if let variantError { throw variantError }
        favourites[id] = isFavourite
    }

    static func variant(_ name: String) -> RecipeVariant {
        RecipeVariant(id: UUID(), name: name, current: RecipeVersion(
            id: UUID(), number: 1, content: content, createdBy: nil, createdAt: Date(), changeNote: "No eggs"))
    }

    static func edited(_ variant: RecipeVariant, note: String = "Less salt") -> RecipeEditResult {
        RecipeEditResult(
            version: RecipeVersion(
                id: UUID(), number: variant.current.number + 1, content: content, createdBy: nil, createdAt: Date(), changeNote: note),
            highlights: RecipeHighlights(ingredients: [0], steps: []), eaters: [], conflicts: [])
    }

    func delete(recipe id: UUID) async throws {
        if let deleteError { throw deleteError }
        deleted.append(id)
    }

    func versions(of variant: RecipeVariant.ID) async throws -> [RecipeVersion] {
        saved.flatMap(\.variants).filter { $0.id == variant }.map(\.current)
    }

    func restore(_ version: RecipeVersion.ID, in variant: RecipeVariant.ID, over current: RecipeVersion.ID) async throws -> RecipeVersion {
        if let restoreError { throw restoreError }
        restored.append((version, over: current))
        return RecipeVersion(
            id: UUID(), number: restored.count + 2, content: Self.content, createdBy: nil, createdAt: Date(),
            changeNote: ChangeNote.restored(1))
    }

    func pantrySummary(today: Day) async throws -> PantrySummary { PantrySummary(itemCount: 3, expiringSoon: ["dill"]) }

    static let content = RecipeContent(
        servings: 4, totalMinutes: 50,
        ingredients: [
            Ingredient(name: "Spanac", quantity: 500, unit: "g", allergens: [], productID: UUID()),
            Ingredient(name: "Brânză telemea", quantity: 250, unit: "g", allergens: ["milk"], productID: nil),
        ],
        steps: ["Coace."])

    static func recipe(_ title: String, editedAt: Date = Date()) -> Recipe {
        Recipe(id: UUID(), title: title, cover: 2, variants: [
            RecipeVariant(id: UUID(), name: "Original", current: RecipeVersion(
                id: UUID(), number: 1, content: content, createdBy: nil, createdAt: editedAt)),
        ])
    }

    static func generated(_ recipe: Recipe?, conflicts: [AllergyConflict] = [], unchecked: [UncheckedAllergy] = []) -> GeneratedRecipe {
        GeneratedRecipe(
            title: recipe?.title ?? "Trout", cover: 2, content: content, saved: recipe,
            eaters: [Eater(userID: UUID(), name: "Ana")], conflicts: conflicts, unchecked: unchecked)
    }
}
