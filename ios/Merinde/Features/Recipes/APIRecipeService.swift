import Foundation

/// Recipes on our server ([addresses](../../../../docs/api.md#recipes)).
struct APIRecipeService: RecipeService {
    let client: APIClient

    func recipes() async throws -> [Recipe] {
        struct Reply: Decodable { let recipes: [RecipeRow] }
        let reply: Reply = try await client.call(.get, "v1/recipes")
        return reply.recipes.compactMap(\.recipe)
    }

    func generate(_ request: RecipeRequest, _ call: AICall) async throws -> GeneratedRecipe {
        struct Body: Encodable {
            let request: String
            let servings: Int
            let use_pantry: Bool
            let eaters: [UUID]?
        }
        struct Reply: Decodable {
            struct Draft: Decodable {
                let title: String
                let cover_colour: Int
                let content: RecipeContent
                let times: RecipeTimes?

                private enum CodingKeys: CodingKey { case title, cover_colour, content, times }

                init(from decoder: Decoder) throws {
                    let container = try decoder.container(keyedBy: CodingKeys.self)
                    title = try container.decode(String.self, forKey: .title)
                    cover_colour = try container.decode(Int.self, forKey: .cover_colour)
                    content = try container.decode(RecipeContent.self, forKey: .content)
                    times = container.times(forKey: .times, of: content)
                }
            }

            let recipe: RecipeRow?
            let draft: Draft?
            let eaters: [UUID]
            let checks: [MemberCheck]
        }
        let reply: Reply = try await client.ask("v1/ai/recipes", call, Body(
            request: request.trimmedText, servings: request.servings, use_pantry: request.usePantry, eaters: request.eaters?.inOrder))
        if let recipe = reply.recipe?.recipe, let content = recipe.original?.current.content {
            return GeneratedRecipe(
                title: recipe.title, cover: recipe.cover, content: content, times: recipe.original?.current.times, saved: recipe,
                eaters: reply.eaters, checks: reply.checks)
        }
        guard let draft = reply.draft else { throw AIFailure.unusableAnswer }
        return GeneratedRecipe(
            title: draft.title, cover: draft.cover_colour, content: draft.content, times: draft.times, saved: nil,
            eaters: reply.eaters, checks: reply.checks)
    }

    func edit(_ request: RecipeEditRequest, _ call: AICall) async throws -> RecipeEditResult {
        struct Body: Encodable {
            let variant_id: UUID
            let version: Int
            let change: String
            let eaters: [UUID]?
        }
        struct Reply: Decodable {
            let saved: Bool
            let version: RecipeVersionRow?
            let changes: RecipeHighlights?
            let eaters: [UUID]
            let checks: [MemberCheck]
        }
        let reply: Reply = try await client.ask("v1/ai/edits", call, Body(
            variant_id: request.variantID, version: request.version, change: request.text, eaters: request.eaters?.inOrder))
        let version = reply.version?.readable
        if reply.saved, version == nil { throw AIFailure.unusableAnswer }
        return RecipeEditResult(version: version, highlights: reply.changes ?? RecipeHighlights(), eaters: reply.eaters, checks: reply.checks)
    }

    func makeVariant(_ request: RecipeEditRequest, _ call: AICall) async throws -> NewVariantResult {
        struct Body: Encodable {
            let variant_id: UUID
            let version: Int
            let request: String
            let eaters: [UUID]?
        }
        struct Reply: Decodable {
            let saved: Bool
            let variant: RecipeVariantRow?
            let eaters: [UUID]
            let checks: [MemberCheck]
        }
        let reply: Reply = try await client.ask("v1/ai/variants", call, Body(
            variant_id: request.variantID, version: request.version, request: request.text, eaters: request.eaters?.inOrder))
        let variant = reply.variant?.variant
        if reply.saved, variant == nil { throw AIFailure.unusableAnswer }
        return NewVariantResult(variant: variant, eaters: reply.eaters, checks: reply.checks)
    }

    func addStepTimes(to variant: RecipeVariant.ID, version: Int, _ call: AICall) async throws -> RecipeVersion {
        struct Body: Encodable {
            let variant_id: UUID
            let version: Int
        }
        struct Reply: Decodable { let version: RecipeVersionRow }
        let reply: Reply = try await client.ask("v1/ai/step-times", call, Body(variant_id: variant, version: version))
        guard let version = reply.version.readable, version.times != nil else { throw AIFailure.unusableAnswer }
        return version
    }

    func nutrition(of versions: [RecipeVersion.ID], _ call: AICall) async throws -> NutritionAnswer {
        struct Body: Encodable { let version_ids: [UUID] }
        struct Reply: Decodable {
            struct Row: Decodable {
                let id: UUID
                let nutrition: RecipeNutrition?

                private enum CodingKeys: CodingKey { case id, nutrition }

                init(from decoder: Decoder) throws {
                    let container = try decoder.container(keyedBy: CodingKeys.self)
                    id = try container.decode(UUID.self, forKey: .id)
                    nutrition = try? container.decode(RecipeNutrition.self, forKey: .nutrition)
                }
            }

            let versions: [Row]
            let left: Int?
        }
        let reply: Reply = try await client.ask("v1/ai/nutrition", call, Body(version_ids: versions))
        return NutritionAnswer(
            versions: reply.versions.reduce(into: [:]) { $0[$1.id] = $1.nutrition }, left: reply.left ?? 0)
    }

    func stop(_ call: AICall) async throws -> Bool { try await client.stop(call) }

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
    let checks: [MemberCheck]
    let times: RecipeTimes?
    let nutrition: RecipeNutrition?
    let photos: [StepPhoto]

    private enum CodingKeys: CodingKey { case id, number, content, change_note, created_by, created_at, checks, times, nutrition, photos }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        number = try container.decode(Int.self, forKey: .number)
        content = try? container.decode(RecipeContent.self, forKey: .content)
        change_note = try container.decodeIfPresent(String.self, forKey: .change_note)
        created_by = try container.decodeIfPresent(UUID.self, forKey: .created_by)
        created_at = try container.decode(Date.self, forKey: .created_at)
        checks = try container.decode([MemberCheck].self, forKey: .checks)
        times = container.times(forKey: .times, of: content)
        nutrition = container.nutrition(forKey: .nutrition, of: content)
        photos = try container.decodeIfPresent([StepPhoto].self, forKey: .photos) ?? []
    }

    var readable: RecipeVersion? {
        content.map {
            RecipeVersion(
                id: id, number: number, content: $0, createdBy: created_by, createdAt: created_at, changeNote: change_note, checks: checks,
                times: times, nutrition: nutrition, photos: photos)
        }
    }
}

struct RecipeVariantRow: Decodable {
    let id: UUID
    let name: String
    let is_favourite: Bool
    let current: RecipeVersionRow?
    let cover_photo_id: UUID?

    var variant: RecipeVariant? {
        current?.readable.map { RecipeVariant(id: id, name: name, isFavourite: is_favourite, current: $0, coverPhoto: cover_photo_id) }
    }
}

struct RecipeRow: Decodable {
    let id: UUID
    let title: String
    let cover_colour: Int
    let cover_photo_id: UUID?
    let variants: [RecipeVariantRow]

    /// Nil for a recipe without any readable version, which there is nothing to show of.
    var recipe: Recipe? {
        let variants = variants.compactMap(\.variant)
        return variants.isEmpty ? nil : Recipe(id: id, title: title, cover: cover_colour, variants: variants, coverPhoto: cover_photo_id)
    }
}
