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
            .select("id, quantity, unit, level, expires_on, expiry_estimated, product(canonical_name, category)")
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

    func add(_ drafts: [DraftItem], household: UUID) async throws -> [PantryItem] {
        let rows: [PantryStockRow] = try await client
            .rpc("add_pantry_items", params: AddPantryItemsBody(p_household_id: household, items: drafts.map(NewPantryItem.init)))
            .execute().value
        return zip(rows, drafts).map { row, draft in PantryItem(id: row.id, name: draft.title, stock: row.stock) }
    }

    func edit(_ id: PantryItem.ID, _ change: PantryEdit) async throws -> PantryStock {
        let row: PantryStockRow = try await client
            .rpc("edit_pantry_item", params: EditPantryItemBody(p_item_id: id, changes: change)).execute().value
        return row.stock
    }

    func delete(_ id: PantryItem.ID) async throws {
        try await client.from("pantry_item").delete().eq("id", value: id).execute()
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

/// A `pantry_item` as the backend's functions return it.
struct PantryStockRow: Decodable {
    let id: UUID
    let quantity: Double?
    let unit: PantryUnit?
    let level: StockLevel?
    let expires_on: Day?
    let expiry_estimated: Bool

    var stock: PantryStock {
        PantryStock(
            amount: PantryAmount(quantity: quantity, unit: unit, level: level), expiresOn: expires_on, isEstimated: expiry_estimated)
    }
}

/// The same with its product, for the list.
struct PantryItemRow: Decodable {
    struct Product: Decodable {
        let canonical_name: String
        let category: String?
    }

    private enum CodingKeys: CodingKey { case product }

    let product: Product
    let row: PantryStockRow

    init(from decoder: Decoder) throws {
        row = try PantryStockRow(from: decoder)
        product = try decoder.container(keyedBy: CodingKeys.self).decode(Product.self, forKey: .product)
    }

    var item: PantryItem {
        PantryItem(id: row.id, name: product.canonical_name, category: product.category, stock: row.stock)
    }
}

struct EditPantryItemBody: Encodable {
    let p_item_id: UUID
    let changes: PantryEdit
}

/// Only the keys that change; `expires_on: null` asks for the estimate back.
extension PantryEdit: Encodable {
    private enum CodingKeys: CodingKey { case quantity, unit, level, expires_on }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch amount {
        case .quantity(let value, let unit):
            try container.encode(value, forKey: .quantity)
            try container.encode(unit, forKey: .unit)
        case .level(let level): try container.encode(level, forKey: .level)
        case nil: break
        }
        switch expiry {
        case .on(let day): try container.encode(day, forKey: .expires_on)
        case .unknown: try container.encodeNil(forKey: .expires_on)
        case nil: break
        }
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
