import Foundation
import Supabase

/// The pantry through the backend: `pantry-parse` reads a list, `add_pantry_items` saves it, and
/// everything else goes straight to the tables, where Row Level Security shows only the household's own.
struct SupabasePantryService: PantryService {
    private let client: SupabaseClient

    init(client: SupabaseClient) {
        self.client = client
    }

    func items() async throws -> [PantryItem] {
        let rows: [PantryItemRow] = try await client.from("pantry_item")
            .select("id, quantity, unit, level, expires_on, expiry_estimated, product(canonical_name)")
            .execute().value
        return rows.map(\.item)
    }

    func read(_ text: String, household: UUID, today: Day, language: String) async throws -> [DraftItem] {
        do {
            let reply: PantryParseReply = try await client.functions.invoke(
                "pantry-parse",
                options: FunctionInvokeOptions(body: PantryParseBody(
                    household_id: household, text: text, locale: language, today: today)))
            return reply.items.map(\.draft)
        } catch let FunctionsError.httpError(status, data) {
            let code = (try? JSONDecoder().decode(FunctionErrorBody.self, from: data))?.error
            throw AIFailure(status: status, code: code)
        } catch is DecodingError {
            throw AIFailure.unusableAnswer
        }
    }

    func add(_ drafts: [DraftItem], household: UUID) async throws -> [PantryItem.ID] {
        let rows: [IDRow] = try await client
            .rpc("add_pantry_items", params: AddPantryItemsBody(p_household_id: household, items: drafts.map(NewPantryItem.init)))
            .execute().value
        return rows.map(\.id)
    }

    func undoAdd(_ ids: [PantryItem.ID]) async throws {
        // Deleting an item only unlinks its history, so the history is looked up first and goes last:
        // if that part fails, the pantry is still right.
        let events: [IDRow] = try await client.from("pantry_event").select("id").in("pantry_item_id", values: ids).execute().value
        try await client.from("pantry_item").delete().in("id", values: ids).execute()
        try await client.from("pantry_event").delete().in("id", values: events.map(\.id)).execute()
    }
}

private struct IDRow: Decodable {
    let id: UUID
}

struct PantryItemRow: Decodable {
    struct Product: Decodable { let canonical_name: String }

    let id: UUID
    let quantity: Double?
    let unit: PantryUnit?
    let level: StockLevel?
    let expires_on: Day?
    let expiry_estimated: Bool
    let product: Product

    var item: PantryItem {
        PantryItem(
            id: id, name: product.canonical_name, amount: PantryAmount(quantity: quantity, unit: unit, level: level),
            expiresOn: expires_on, isEstimated: expiry_estimated)
    }
}

struct PantryParseBody: Encodable {
    let household_id: UUID
    let text: String
    let locale: String
    let today: Day
}

struct PantryParseReply: Decodable {
    struct Item: Decodable {
        let name: String
        let quantity: Double?
        let unit: PantryUnit?
        let level: StockLevel?
        let expires_on: Day?
        let expiry_estimated: Bool
        let product: ProductMatch?

        var draft: DraftItem {
            DraftItem(
                name: name, amount: PantryAmount(quantity: quantity, unit: unit, level: level),
                expiresOn: expires_on, isEstimated: expiry_estimated, match: product)
        }
    }

    let items: [Item]
}

struct AddPantryItemsBody: Encodable {
    let p_household_id: UUID
    let items: [NewPantryItem]
}

struct NewPantryItem: Encodable {
    /// Nil makes the backend look for a product with this name, or add one for the household.
    let product_id: UUID?
    let name: String
    let quantity: Double?
    let unit: PantryUnit?
    let level: StockLevel?
    let expires_on: Day?
    let expiry_estimated: Bool

    init(_ draft: DraftItem) {
        product_id = draft.usesMatch ? draft.match?.id : nil
        name = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        switch draft.amount {
        case .quantity(let value, let unit): (quantity, self.unit, level) = (value, unit, nil)
        case .level(let value): (quantity, unit, level) = (nil, nil, value)
        }
        expires_on = draft.expiresOn
        expiry_estimated = draft.isEstimated
    }
}
