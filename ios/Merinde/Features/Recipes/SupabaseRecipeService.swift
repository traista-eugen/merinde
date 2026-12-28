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
                id, title, cover_colour, recipe_variant(id, name, is_favourite, created_at, \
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
        let reply: GenerateReply = try await invoke(
            "recipe-generate", GenerateBody(request, today: today, language: language))
        return reply.generated(by: client.auth.currentUser?.id, at: Date())
    }

    func edit(_ request: RecipeEditRequest, today: Day, language: String) async throws -> RecipeEditResult {
        let reply: EditReply = try await invoke("recipe-edit", EditBody(request, today: today, language: language))
        return reply.result
    }

    func makeVariant(_ request: RecipeEditRequest, today: Day, language: String) async throws -> NewVariantResult {
        let reply: NewVariantReply = try await invoke(
            "recipe-variant", NewVariantBody(request, today: today, language: language))
        return reply.result
    }

    func rename(variant id: RecipeVariant.ID, to name: String) async throws {
        // `single` fails when no row was changed, so a variant someone deleted isn't reported as renamed.
        try await client.from("recipe_variant").update(["name": name]).eq("id", value: id).select("id").single().execute()
    }

    func setFavourite(_ isFavourite: Bool, variant id: RecipeVariant.ID) async throws {
        try await client.from("recipe_variant").update(["is_favourite": isFavourite]).eq("id", value: id)
            .select("id").single().execute()
    }

    func delete(variant id: RecipeVariant.ID) async throws {
        try await client.from("recipe_variant").delete().eq("id", value: id).execute()
    }

    private func invoke<Reply: Decodable>(_ function: String, _ body: some Encodable) async throws -> Reply {
        do {
            return try await client.functions.invoke(function, options: FunctionInvokeOptions(body: body))
        } catch let FunctionsError.httpError(status, data) {
            let code = (try? JSONDecoder().decode(FunctionErrorBody.self, from: data))?.error
            throw AIFailure(status: status, code: code)
        } catch is DecodingError {
            throw AIFailure.unusableAnswer
        }
    }

    func delete(recipe id: UUID) async throws {
        try await client.from("recipe").delete().eq("id", value: id).execute()
    }

    func versions(of variant: RecipeVariant.ID) async throws -> [RecipeVersion] {
        let rows: [RecipeRow.Version] = try await client.from("recipe_version")
            .select("id, version, content, change_note, created_by, created_at")
            .eq("recipe_variant_id", value: variant)
            .order("version", ascending: false)
            .execute().value
        return rows.compactMap(\.readable)
    }

    func restore(_ version: RecipeVersion) async throws -> RecipeVersion {
        // Copied from the table, not from `version`: this app may not know every field of the content.
        let old: StoredVersion = try await client.from("recipe_version")
            .select("household_id, recipe_variant_id, content")
            .eq("id", value: version.id)
            .single().execute().value
        do {
            return try await add(old, note: ChangeNote.restored(version.number))
        } catch let error as PostgrestError where error.code == "23505" {
            // Someone else saved a version in between and took the number.
            return try await add(old, note: ChangeNote.restored(version.number))
        }
    }

    private func add(_ old: StoredVersion, note: String) async throws -> RecipeVersion {
        let newest: VersionNumber = try await client.from("recipe_version")
            .select("version")
            .eq("recipe_variant_id", value: old.recipe_variant_id)
            .order("version", ascending: false)
            .limit(1).single().execute().value
        let row: RecipeRow.Version = try await client.from("recipe_version")
            .insert(NewVersion(old, number: newest.version + 1, note: note))
            .select("id, version, content, change_note, created_by, created_at")
            .single().execute().value
        guard let saved = row.readable else { throw AIFailure.unusableAnswer }
        return saved
    }

    func pantrySummary(today: Day) async throws -> PantrySummary {
        let rows: [PantrySummaryRow] = try await client.from("pantry_item")
            .select("level, expires_on, product(canonical_name)")
            .order("expires_on", ascending: true)
            .execute().value
        return PantrySummaryRow.summary(of: rows, today: today)
    }
}

private struct StoredVersion: Decodable {
    let household_id: UUID
    let recipe_variant_id: UUID
    let content: AnyJSON
}

private struct VersionNumber: Decodable {
    let version: Int
}

private struct NewVersion: Encodable {
    let household_id: UUID
    let recipe_variant_id: UUID
    let version: Int
    let content: AnyJSON
    let change_note: String

    init(_ old: StoredVersion, number: Int, note: String) {
        household_id = old.household_id
        recipe_variant_id = old.recipe_variant_id
        version = number
        content = old.content
        change_note = note
    }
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

struct EditBody: Encodable {
    let variantId: String
    let version: Int
    let change: String
    let locale: String
    let eaters: [String]?
    let today: Day

    init(_ request: RecipeEditRequest, today: Day, language: String) {
        variantId = request.variantID.uuidString.lowercased()
        version = request.version
        change = request.text
        locale = language
        // Lower case, as in `GenerateBody`.
        eaters = request.eaters.map { $0.map { $0.uuidString.lowercased() }.sorted() }
        self.today = today
    }
}

/// The same, with the change under the name `recipe-variant` has for it.
struct NewVariantBody: Encodable {
    let edit: EditBody

    init(_ request: RecipeEditRequest, today: Day, language: String) {
        edit = EditBody(request, today: today, language: language)
    }

    enum CodingKeys: String, CodingKey {
        case variantId, version, request, locale, eaters, today
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(edit.variantId, forKey: .variantId)
        try container.encode(edit.version, forKey: .version)
        try container.encode(edit.change, forKey: .request)
        try container.encode(edit.locale, forKey: .locale)
        try container.encodeIfPresent(edit.eaters, forKey: .eaters)
        try container.encode(edit.today, forKey: .today)
    }
}

/// A version as the edge functions return it.
struct VersionReply: Decodable {
    let id: UUID
    let number: Int
    let content: RecipeContent
    let changeNote: String
    let createdBy: UUID
    /// Postgres's own format, with microseconds.
    let createdAt: String

    var version: RecipeVersion {
        RecipeVersion(
            id: id, number: number, content: content, createdBy: createdBy,
            createdAt: (try? Date(createdAt, strategy: .iso8601.time(includingFractionalSeconds: true)))
                ?? (try? Date(createdAt, strategy: .iso8601)) ?? Date(),
            changeNote: changeNote)
    }
}

struct EditReply: Decodable {
    let version: VersionReply?
    let changes: RecipeHighlights?
    let eaters: [Eater]
    let allergyConflicts: [AllergyConflict]

    var result: RecipeEditResult {
        RecipeEditResult(
            version: version?.version, highlights: changes ?? RecipeHighlights(), eaters: eaters, conflicts: allergyConflicts)
    }
}

struct NewVariantReply: Decodable {
    struct Variant: Decodable {
        let id: UUID
        let name: String
        let version: VersionReply
    }

    let variant: Variant?
    let eaters: [Eater]
    let allergyConflicts: [AllergyConflict]

    var result: NewVariantResult {
        NewVariantResult(
            variant: variant.map { RecipeVariant(id: $0.id, name: $0.name, current: $0.version.version) },
            eaters: eaters, conflicts: allergyConflicts)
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
        let is_favourite: Bool
        let recipe_version: [Version]
    }

    struct Version: Decodable {
        let id: UUID
        let version: Int
        /// Nil when this version of the app can't read it, so one odd recipe doesn't hide all the others.
        let content: RecipeContent?
        let change_note: String?
        let created_by: UUID?
        let created_at: Date

        var readable: RecipeVersion? {
            content.map {
                RecipeVersion(
                    id: id, number: version, content: $0, createdBy: created_by, createdAt: created_at,
                    changeNote: change_note)
            }
        }

        enum CodingKeys: String, CodingKey {
            case id, version, content, change_note, created_by, created_at
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(UUID.self, forKey: .id)
            version = try container.decode(Int.self, forKey: .version)
            content = try? container.decode(RecipeContent.self, forKey: .content)
            change_note = try container.decodeIfPresent(String.self, forKey: .change_note)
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
            variant.recipe_version.max { $0.version < $1.version }?.readable
                .map { RecipeVariant(id: variant.id, name: variant.name, isFavourite: variant.is_favourite, current: $0) }
        }
        guard !variants.isEmpty else { return nil }
        return Recipe(id: id, title: title, cover: cover_colour, variants: variants)
    }
}

struct PantrySummaryRow: Decodable {
    struct Product: Decodable { let canonical_name: String }

    let level: String?
    let expires_on: Day?
    let product: Product?

    static func summary(of rows: [PantrySummaryRow], today: Day) -> PantrySummary {
        let present = rows.filter { $0.level != "out" }
        let soon = present
            .filter { row in row.expires_on.map { (0...2).contains($0.days(since: today)) } ?? false }
            .sorted { $0.expires_on! < $1.expires_on! }
        return PantrySummary(itemCount: present.count, expiringSoon: soon.compactMap { $0.product?.canonical_name })
    }
}
