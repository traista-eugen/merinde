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
    let totalMinutes: Int
    let ingredients: [Ingredient]
    let steps: [String]

    enum CodingKeys: String, CodingKey {
        case servings, ingredients, steps
        case totalMinutes = "total_minutes"
    }
}

struct RecipeVersion: Equatable, Sendable, Identifiable {
    let id: UUID
    let number: Int
    let content: RecipeContent
    let createdBy: UUID?
    let createdAt: Date
    /// What changed, as stored; `ChangeNote.text` makes it readable. Only filled in for the history.
    var changeNote: String?
}

struct RecipeVariant: Equatable, Sendable, Identifiable {
    static let maxNameLength = 40

    let id: UUID
    var name: String
    /// For the whole household.
    var isFavourite = false
    /// The highest version, which is the one people cook from.
    var current: RecipeVersion
}

/// A saved recipe with its variants, oldest variant ("Original") first.
struct Recipe: Equatable, Sendable, Identifiable {
    let id: UUID
    let title: String
    /// 1 to 6, see the design system's recipe covers.
    let cover: Int
    var variants: [RecipeVariant]

    var original: RecipeVariant? { variants.first }
    var isFavourite: Bool { variants.contains(where: \.isFavourite) }
    var editedAt: Date { variants.map(\.current.createdAt).max() ?? .distantPast }
}

/// Who an allergy check was for.
struct Eater: Codable, Equatable, Sendable, Identifiable {
    let userID: UUID
    let name: String

    var id: UUID { userID }

    enum CodingKeys: String, CodingKey {
        case userID = "userId"
        case name
    }
}

struct AllergyConflict: Codable, Equatable, Sendable {
    let person: String
    let allergy: String
    /// The EU allergen behind it; nil for an allergy the member typed.
    let allergen: String?
    /// The ingredient's name, or the step's text when only a step mentions it.
    let ingredient: String
    let foundBy: [String]

    var isInStep: Bool { foundBy == ["step"] }
}

/// An allergy the backend's check can't cover. It must be shown, never treated as passed.
struct UncheckedAllergy: Codable, Equatable, Hashable, Sendable {
    let person: String
    let allergy: String
}

/// What the cook asked for in the New recipe sheet.
struct RecipeRequest: Equatable, Sendable {
    static let maxLength = 500
    static let servingsRange = 1...20

    var text: String
    var servings = 4
    var usePantry = true
    /// The members eating; nil for everyone.
    var eaters: Set<UUID>?

    var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// The backend counts UTF-16 units, as JavaScript does.
    var isTooLong: Bool { trimmedText.utf16.count > Self.maxLength }
    var canSubmit: Bool { !trimmedText.isEmpty && !isTooLong && eaters?.isEmpty != true }

    /// The same request, asking to leave some ingredients out. A long request is cut to make room.
    func without(_ ingredients: [String]) -> RecipeRequest {
        let list = ingredients.formatted(.list(type: .and))
        let suffix = String(localized: "without \(list)")
        guard suffix.utf16.count + 2 < Self.maxLength else { return self }
        var start = trimmedText
        while start.utf16.count + 2 + suffix.utf16.count > Self.maxLength { start.removeLast() }
        var copy = self
        copy.text = "\(start), \(suffix)"
        return copy
    }
}

/// What `recipe-generate` answered.
struct GeneratedRecipe: Equatable, Sendable {
    let title: String
    let cover: Int
    let content: RecipeContent
    /// Nil when it conflicts with an allergy: then the backend didn't save it.
    let saved: Recipe?
    let eaters: [Eater]
    let conflicts: [AllergyConflict]
    let unchecked: [UncheckedAllergy]
}

/// The pantry in one line, for "Using 23 pantry items · 3 expire soon".
struct PantrySummary: Equatable, Sendable {
    let itemCount: Int
    /// Names of what expires today or in the next two days, soonest first.
    let expiringSoon: [String]
}

extension PantrySummary {
    init(of items: [PantryItem], today: Day) {
        let inStock = items.filter { !$0.amount.isOut }
        let soon = inStock.compactMap { item in item.expiresOn.map { (name: item.name, day: $0) } }
            .filter { (0...2).contains($0.day.days(since: today)) }
            .sorted { $0.day < $1.day }
        self.init(itemCount: inStock.count, expiringSoon: soon.map(\.name))
    }
}
