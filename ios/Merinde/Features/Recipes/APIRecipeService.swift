import Foundation

/// Recipes on our server ([addresses](../../../../docs/api.md#recipes)).
struct APIRecipeService: RecipeService {
    let client: APIClient

    func recipes() async throws -> [Recipe] {
        struct Reply: Decodable { let recipes: [RecipeRow] }
        let reply: Reply = try await client.call(.get, "v1/recipes")
        return reply.recipes.compactMap(\.recipe)
    }

    func generate(_ request: RecipeRequest, today: Day, language: String) async throws -> GeneratedRecipe {
        throw AIFailure.unavailable // comes with the AI requests
    }

    func edit(_ request: RecipeEditRequest, today: Day, language: String) async throws -> RecipeEditResult {
        throw AIFailure.unavailable
    }

    func makeVariant(_ request: RecipeEditRequest, today: Day, language: String) async throws -> NewVariantResult {
        throw AIFailure.unavailable
    }

    func rename(variant id: RecipeVariant.ID, to name: String) async throws {
        let _: ChangedVariantRow = try await client.call(.patch, "v1/variants/\(id)", body: ["name": name])
    }

    func setFavourite(_ isFavourite: Bool, variant id: RecipeVariant.ID) async throws {
        let _: ChangedVariantRow = try await client.call(.patch, "v1/variants/\(id)", body: ["is_favourite": isFavourite])
    }

    func delete(variant id: RecipeVariant.ID) async throws { try await client.run(.delete, "v1/variants/\(id)") }

    func delete(recipe id: UUID) async throws { try await client.run(.delete, "v1/recipes/\(id)") }

    func versions(of variant: RecipeVariant.ID) async throws -> [RecipeVersion] {
        struct Reply: Decodable { let versions: [RecipeVersionRow] }
        let reply: Reply = try await client.call(.get, "v1/variants/\(variant)/versions")
        return reply.versions.compactMap(\.readable)
    }

    func restore(_ version: RecipeVersion.ID, in variant: RecipeVariant.ID, over current: RecipeVersion.ID) async throws -> RecipeVersion {
        let row: RecipeVersionRow = try await client.call(
            .post, "v1/variants/\(variant)/versions", body: ["restore": version, "current": current])
        guard let saved = row.readable else { throw APIError.unreadable }
        return saved
    }

    func pantrySummary(today: Day) async throws -> PantrySummary {
        let reply: PantryReply = try await client.call(.get, "v1/pantry")
        return PantrySummary(of: reply.items.map(\.item), today: today)
    }
}

private struct ChangedVariantRow: Decodable { let id: UUID }

struct RecipeVersionRow: Decodable {
    let id: UUID
    let number: Int
    /// Nil when this version of the app can't read it, so one odd recipe doesn't hide all the others.
    let content: RecipeContent?
    let change_note: String?
    let created_by: UUID?
    let created_at: Date

    private enum CodingKeys: CodingKey { case id, number, content, change_note, created_by, created_at }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        number = try container.decode(Int.self, forKey: .number)
        content = try? container.decode(RecipeContent.self, forKey: .content)
        change_note = try container.decodeIfPresent(String.self, forKey: .change_note)
        created_by = try container.decodeIfPresent(UUID.self, forKey: .created_by)
        created_at = try container.decode(Date.self, forKey: .created_at)
    }

    var readable: RecipeVersion? {
        content.map {
            RecipeVersion(id: id, number: number, content: $0, createdBy: created_by, createdAt: created_at, changeNote: change_note)
        }
    }
}

struct RecipeVariantRow: Decodable {
    let id: UUID
    let name: String
    let is_favourite: Bool
    let current: RecipeVersionRow?

    var variant: RecipeVariant? {
        current?.readable.map { RecipeVariant(id: id, name: name, isFavourite: is_favourite, current: $0) }
    }
}

struct RecipeRow: Decodable {
    let id: UUID
    let title: String
    let cover_colour: Int
    let variants: [RecipeVariantRow]

    /// Nil for a recipe without any readable version, which there is nothing to show of.
    var recipe: Recipe? {
        let variants = variants.compactMap(\.variant)
        return variants.isEmpty ? nil : Recipe(id: id, title: title, cover: cover_colour, variants: variants)
    }
}
