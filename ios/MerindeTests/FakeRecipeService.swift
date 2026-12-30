import XCTest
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

    /// The next scripted answer. A call without one is one too many, which would cost money: the test fails, without a crash.
    private func next<Answer>(_ answers: inout [Result<Answer, Error>], _ call: String = #function) throws -> Answer {
        guard !answers.isEmpty else {
            XCTFail("One call too many: \(call)")
            throw URLError(.badServerResponse)
        }
        return try answers.removeFirst().get()
    }

    /// Of everything asked of the AI, in order.
    private(set) var calls: [AICall] = []
    /// Calls given up, and whether they were still running.
    private(set) var stopped: [AICall] = []
    var stopWorks = true

    func stop(_ call: AICall) async throws -> Bool {
        stopped.append(call)
        return stopWorks
    }

    private(set) var loads = 0

    func recipes() async throws -> [Recipe] {
        loads += 1
        let answer = saved
        try await whileWaiting?()
        if let loadError { throw loadError }
        return answer
    }

    func generate(_ request: RecipeRequest, _ call: AICall) async throws -> GeneratedRecipe {
        calls.append(call)
        requests.append(request)
        try await whileWaiting?()
        return try (answers.count > 1 ? answers.removeFirst() : answers[0]).get()
    }

    /// The answers to `edit`, in order; the last one repeats.
    var edits: [Result<RecipeEditResult, Error>] = []
    private(set) var editRequests: [RecipeEditRequest] = []

    func edit(_ request: RecipeEditRequest, _ call: AICall) async throws -> RecipeEditResult {
        calls.append(call)
        editRequests.append(request)
        try await whileWaiting?()
        return try (edits.count > 1 ? edits.removeFirst() : edits[0]).get()
    }

    /// The answers to `makeVariant`, in order.
    var newVariants: [Result<NewVariantResult, Error>] = []
    private(set) var variantRequests: [RecipeEditRequest] = []
    var savesVariants = true
    var variantError: Error?
    private(set) var renamed: [String] = []
    private(set) var deletedVariants: [RecipeVariant.ID] = []

    func makeVariant(_ request: RecipeEditRequest, _ call: AICall) async throws -> NewVariantResult {
        calls.append(call)
        variantRequests.append(request)
        try await whileWaiting?()
        let result = try next(&newVariants)
        // As the server does, unless it is an old answer to a variant that is there or was deleted.
        if let new = result.variant, savesVariants, !saved.contains(where: { $0.variants.contains { $0.id == new.id } }) {
            for index in saved.indices where saved[index].variants.contains(where: { $0.id == request.variantID }) { saved[index].variants.append(new) }
        }
        return result
    }

    /// The answers to `addStepTimes`, in order.
    var timed: [Result<RecipeVersion, Error>] = []
    private(set) var timesAskedFor: [Int] = []

    func addStepTimes(to variant: RecipeVariant.ID, version: Int, _ call: AICall) async throws -> RecipeVersion {
        calls.append(call)
        timesAskedFor.append(version)
        try await whileWaiting?()
        return try next(&timed)
    }

    /// The answers to `nutrition`, in order.
    var estimates: [Result<NutritionAnswer, Error>] = []
    private(set) var nutritionAskedFor: [[RecipeVersion.ID]] = []

    func nutrition(of versions: [RecipeVersion.ID], _ call: AICall) async throws -> NutritionAnswer {
        calls.append(call)
        nutritionAskedFor.append(versions)
        try await whileWaiting?()
        let answer = try next(&estimates)
        // As the server does: whoever reads the recipes next gets them too.
        for index in saved.indices {
            for place in saved[index].variants.indices {
                guard let nutrition = answer.versions[saved[index].variants[place].current.id] else { continue }
                saved[index].variants[place].current.nutrition = nutrition
            }
        }
        return answer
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
    private(set) var favouriteCalls: [Bool] = []
    var whileSavingFavourite: (@Sendable () async -> Void)?

    func setFavourite(_ isFavourite: Bool, variant id: RecipeVariant.ID) async throws {
        favouriteCalls.append(isFavourite)
        await whileSavingFavourite?()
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
            highlights: RecipeHighlights(ingredients: [0], steps: []), eaters: [], checks: [])
    }

    func delete(recipe id: UUID) async throws {
        if let deleteError { throw deleteError }
        deleted.append(id)
    }

    /// The answer to `versions`; without it, the current one.
    var history: [RecipeVersion]?

    func versions(of variant: RecipeVariant.ID) async throws -> [RecipeVersion] {
        history ?? saved.flatMap(\.variants).filter { $0.id == variant }.map(\.current)
    }

    func restore(_ version: RecipeVersion.ID, in variant: RecipeVariant.ID, over current: RecipeVersion.ID) async throws -> RecipeVersion {
        if let restoreError { throw restoreError }
        restored.append((version, over: current))
        return RecipeVersion(
            id: UUID(), number: restored.count + 2, content: Self.content, createdBy: nil, createdAt: Date(),
            changeNote: ChangeNote.restored(1))
    }

    func pantrySummary(today: Day) async throws -> PantrySummary { PantrySummary(itemCount: 3, expiringSoon: ["dill"]) }

    static let content = content(servings: 4)

    static func content(servings: Int) -> RecipeContent { RecipeContent(
        servings: servings, totalMinutes: 50,
        ingredients: [
            Ingredient(name: "Spanac", quantity: 500, unit: "g", allergens: [], productID: UUID()),
            Ingredient(name: "Brânză telemea", quantity: 250, unit: "g", allergens: ["milk"], productID: nil),
        ],
        steps: ["Coace."]) }

    /// The first ingredient has nuts, to which this member is allergic.
    static func nuts(_ member: UUID) -> MemberCheck {
        MemberCheck(userID: member, conflicts: [AllergyConflict(allergy: "nuts", allergen: "nuts", ingredient: 0, step: nil, text: "almonds")])
    }

    static func recipe(_ title: String, editedAt: Date = Date()) -> Recipe {
        Recipe(id: UUID(), title: title, cover: 2, variants: [
            RecipeVariant(id: UUID(), name: "Original", current: RecipeVersion(
                id: UUID(), number: 1, content: content, createdBy: nil, createdAt: editedAt)),
        ])
    }

    static func generated(_ recipe: Recipe?, checks: [MemberCheck] = []) -> GeneratedRecipe {
        GeneratedRecipe(
            title: recipe?.title ?? "Trout", cover: 2, content: content, saved: recipe,
            eaters: checks.map(\.userID), checks: checks)
    }
}
