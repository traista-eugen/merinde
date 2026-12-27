import Foundation
import Supabase

/// Recipes through the backend: `recipe-generate` writes and saves them, and reads go straight to the
/// tables, where Row Level Security shows only the household's own.
struct SupabaseRecipeService: RecipeService {
    private let client: SupabaseClient

    init(client: SupabaseClient) {
        self.client = client
    }

    func recipes() async throws -> [Recipe] {
        let rows: [RecipeRow] = try await client.from("recipe")
            .select("""
                id, title, cover_colour, recipe_variant(id, name, created_at, \
                recipe_version(id, version, content, created_by, created_at))
                """)
            // Only each variant's newest version.
            .order("created_at", ascending: true, referencedTable: "recipe_variant")
            .order("version", ascending: false, referencedTable: "recipe_variant.recipe_version")
            .limit(1, referencedTable: "recipe_variant.recipe_version")
            .execute().value
        return rows.compactMap(\.recipe)
    }

    func generate(_ request: RecipeRequest, today: Day, language: String) async throws -> GeneratedRecipe {
        do {
            let reply: GenerateReply = try await client.functions.invoke(
                "recipe-generate",
                options: FunctionInvokeOptions(body: GenerateBody(request, today: today, language: language)))
            let userID = client.auth.currentUser?.id
            return reply.generated(by: userID, at: Date())
        } catch let FunctionsError.httpError(status, data) {
            let code = (try? JSONDecoder().decode(FunctionErrorBody.self, from: data))?.error
            throw RecipeFailure(status: status, code: code)
        } catch is DecodingError {
            throw RecipeFailure.unusableAnswer
        }
    }

    func delete(recipe id: UUID) async throws {
        try await client.from("recipe").delete().eq("id", value: id).execute()
    }

    func pantrySummary(today: Day) async throws -> PantrySummary {
        let rows: [PantryRow] = try await client.from("pantry_item")
            .select("level, expires_on, product(canonical_name)")
            .order("expires_on", ascending: true)
            .execute().value
        return PantryRow.summary(of: rows, today: today)
    }
}

struct FunctionErrorBody: Decodable {
    let error: String
}

struct GenerateBody: Encodable {
    let request: String
    let locale: String
    let servings: Int
    let usePantry: Bool
    let eaters: [UUID]?
    let today: Day

    init(_ request: RecipeRequest, today: Day, language: String) {
        self.request = request.trimmedText
        locale = language
        servings = request.servings
        usePantry = request.usePantry
        eaters = request.eaters.map { $0.sorted { $0.uuidString < $1.uuidString } }
        self.today = today
    }

    enum CodingKeys: String, CodingKey {
        case request, locale, servings, usePantry, eaters, today
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(request, forKey: .request)
        try container.encode(locale, forKey: .locale)
        try container.encode(servings, forKey: .servings)
        try container.encode(usePantry, forKey: .usePantry)
        // Postgres writes UUIDs in lower case, and the function compares them as text.
        try container.encodeIfPresent(eaters?.map { $0.uuidString.lowercased() }, forKey: .eaters)
        try container.encode(today, forKey: .today)
    }
}

struct GenerateReply: Decodable {
    struct Body: Decodable {
        let id: UUID?
        let variantId: UUID?
        let versionId: UUID?
        let variantName: String
        let version: Int
        let title: String
        let cover: Int
        let content: RecipeContent
    }

    let saved: Bool
    let recipe: Body
    let eaters: [Eater]
    let allergyConflicts: [AllergyConflict]
    let uncheckedAllergies: [UncheckedAllergy]

    func generated(by userID: UUID?, at date: Date) -> GeneratedRecipe {
        var savedRecipe: Recipe?
        if saved, let id = recipe.id, let variantID = recipe.variantId, let versionID = recipe.versionId {
            let version = RecipeVersion(
                id: versionID, number: recipe.version, content: recipe.content, createdBy: userID, createdAt: date)
            savedRecipe = Recipe(
                id: id, title: recipe.title, cover: recipe.cover,
                variants: [RecipeVariant(id: variantID, name: recipe.variantName, current: version)])
        }
        return GeneratedRecipe(
            title: recipe.title, cover: recipe.cover, content: recipe.content, saved: savedRecipe,
            eaters: eaters, conflicts: allergyConflicts, unchecked: uncheckedAllergies)
    }
}

struct RecipeRow: Decodable {
    struct Variant: Decodable {
        let id: UUID
        let name: String
        let recipe_version: [Version]
    }

    struct Version: Decodable {
        let id: UUID
        let version: Int
        /// Nil when this version of the app can't read it, so one odd recipe doesn't hide all the others.
        let content: RecipeContent?
        let created_by: UUID?
        let created_at: Date

        enum CodingKeys: String, CodingKey {
            case id, version, content, created_by, created_at
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(UUID.self, forKey: .id)
            version = try container.decode(Int.self, forKey: .version)
            content = try? container.decode(RecipeContent.self, forKey: .content)
            created_by = try container.decodeIfPresent(UUID.self, forKey: .created_by)
            created_at = try container.decode(Date.self, forKey: .created_at)
        }
    }

    let id: UUID
    let title: String
    let cover_colour: Int
    let recipe_variant: [Variant]

    /// Nil for a recipe without any readable version, which there is nothing to show of.
    var recipe: Recipe? {
        let variants = recipe_variant.compactMap { variant -> RecipeVariant? in
            guard let version = variant.recipe_version.max(by: { $0.version < $1.version }),
                  let content = version.content
            else { return nil }
            return RecipeVariant(
                id: variant.id, name: variant.name,
                current: RecipeVersion(
                    id: version.id, number: version.version, content: content,
                    createdBy: version.created_by, createdAt: version.created_at))
        }
        guard !variants.isEmpty else { return nil }
        return Recipe(id: id, title: title, cover: cover_colour, variants: variants)
    }
}

struct PantryRow: Decodable {
    struct Product: Decodable { let canonical_name: String }

    let level: String?
    let expires_on: Day?
    let product: Product?

    static func summary(of rows: [PantryRow], today: Day) -> PantrySummary {
        let present = rows.filter { $0.level != "out" }
        let soon = present
            .filter { row in row.expires_on.map { (0...2).contains($0.days(since: today)) } ?? false }
            .sorted { $0.expires_on! < $1.expires_on! }
        return PantrySummary(itemCount: present.count, expiringSoon: soon.compactMap { $0.product?.canonical_name })
    }
}
