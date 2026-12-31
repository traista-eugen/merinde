import Foundation

/// One ingredient, as stored in `recipe_version.content` (docs/architecture.md, `recipe-generate`).
struct Ingredient: Codable, Equatable, Sendable {
    let name: String
    /// Nil, with a nil unit, for "to taste".
    let quantity: Double?
    /// One of the backend's unit codes: g, kg, ml, l, pc, tsp, tbsp, cup, pinch, bunch, clove, slice.
    let unit: String?
    /// EU allergen codes.
    let allergens: [String]
    let productID: UUID?

    enum CodingKeys: String, CodingKey {
        case name, quantity, unit, allergens
        case productID = "product_id"
    }
}

struct RecipeContent: Codable, Equatable, Sendable {
    let servings: Int
    /// Only right for a version without step times: `RecipeVersion.totalMinutes` picks.
    let totalMinutes: Int
    let ingredients: [Ingredient]
    let steps: [String]

    enum CodingKeys: String, CodingKey {
        case servings, ingredients, steps
        case totalMinutes = "total_minutes"
    }
}

/// A photo on a step of a version ([Photos on the steps](../../../../docs/recipe-photos.md#2-photos-on-the-steps)).
struct StepPhoto: Decodable, Equatable, Sendable, Identifiable {
    static let maxPerStep = 5
    static let maxPerVariant = 60
    static let maxCaptionLength = 120

    let id: UUID
    /// From 1; nil under Other photos.
    let step: Int?
    var caption: String?
    var createdBy: UUID?
    var createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, step, caption
        case createdBy = "created_by"
        case createdAt = "created_at"
    }
}

/// The photos of a variant as the server has them, after one was added, moved or taken off.
struct VariantPhotos: Equatable, Sendable {
    /// The newest one, which they belong to.
    let version: RecipeVersion.ID
    let photos: [StepPhoto]
    /// The variant's own.
    let cover: UUID?
}

struct RecipeVersion: Equatable, Sendable, Identifiable {
    let id: UUID
    let number: Int
    let content: RecipeContent
    let createdBy: UUID?
    let createdAt: Date
    /// What changed, as stored; `ChangeNote.text` makes it readable. Only filled in for the history.
    var changeNote: String?
    /// For every member with allergies, whoever eats.
    var checks: [MemberCheck] = []
    /// Nil for one that was saved before steps had times.
    var times: RecipeTimes?
    /// Nil when the server doesn't say anything about it.
    var nutrition: RecipeNutrition?
    /// In the order to show them, those without a step last.
    var photos: [StepPhoto] = []

    var totalMinutes: Int { times?.totalMinutes ?? content.totalMinutes }
}

struct RecipeVariant: Equatable, Sendable, Identifiable {
    static let maxNameLength = 40

    let id: UUID
    var name: String
    /// For the whole household.
    var isFavourite = false
    /// The highest version, which is the one people cook from.
    var current: RecipeVersion
    /// Its own; without one it shows the recipe's.
    var coverPhoto: UUID?
}

/// A saved recipe with its variants, oldest variant ("Original") first.
struct Recipe: Equatable, Sendable, Identifiable {
    let id: UUID
    let title: String
    /// 1 to 6, see the design system's recipe covers.
    let cover: Int
    var variants: [RecipeVariant]
    var coverPhoto: UUID?

    var original: RecipeVariant? { variants.first }
    var isFavourite: Bool { variants.contains(where: \.isFavourite) }
    var hasPhotos: Bool { coverPhoto != nil || variants.contains { $0.coverPhoto != nil || !$0.current.photos.isEmpty } }
    var editedAt: Date { variants.map(\.current.createdAt).max() ?? .distantPast }
}

/// What the cook asked for in the New recipe sheet.
struct RecipeRequest: Equatable, Sendable {
    static let maxLength = 500
    static let servingsRange = 1...20

    var text: String
    var servings = 4
    var usePantry = true
    /// The members who aren't eating.
    var away: Set<UUID> = []
    /// Everyone else, as it is sent; nil for everyone. `RecipesModel` fills it in when it asks.
    var eaters: Set<UUID>?

    var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    // Unicode scalars, as the server counts them.
    var isTooLong: Bool { trimmedText.unicodeScalars.count > Self.maxLength }
    var canSubmit: Bool { !trimmedText.isEmpty && !isTooLong }

    /// The same request, asking to leave some ingredients out. A long request is cut to make room.
    func without(_ ingredients: [String]) -> RecipeRequest {
        let list = ingredients.formatted(.list(type: .and))
        let suffix = String(localized: "without \(list)")
        guard suffix.unicodeScalars.count + 2 < Self.maxLength else { return self }
        var start = trimmedText
        while start.unicodeScalars.count + 2 + suffix.unicodeScalars.count > Self.maxLength { start.removeLast() }
        var copy = self
        copy.text = "\(start), \(suffix)"
        return copy
    }
}

/// The new recipe, saved or not.
struct GeneratedRecipe: Equatable, Sendable {
    let title: String
    let cover: Int
    let content: RecipeContent
    var times: RecipeTimes?
    /// Nil when it goes against an allergy: then the server didn't save it.
    let saved: Recipe?
    /// Whom it was made for, and what was found for them.
    let eaters: [UUID]
    let checks: [MemberCheck]
}

/// The pantry in one line, for "Using 23 pantry items · 3 expire soon".
struct PantrySummary: Equatable, Sendable {
    /// What the AI is offered: neither what is used up nor what is past its date.
    let itemCount: Int
    /// Names of what expires today or in the next two days, soonest first.
    let expiringSoon: [String]
}

extension PantrySummary {
    init(of items: [PantryItem], today: Day) {
        let usable = items.filter { item in !item.amount.isOut && item.expiresOn.map { $0 >= today } ?? true }
        let soon = usable.compactMap { item in item.expiresOn.map { (name: item.name, day: $0) } }
            .filter { $0.day.days(since: today) <= 2 }
            .sorted { $0.day < $1.day }
        self.init(itemCount: usable.count, expiringSoon: soon.map(\.name))
    }
}
