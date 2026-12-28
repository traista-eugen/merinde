import Foundation
import Supabase

/// The pantry through the backend: `pantry-parse` reads a list, `change_pantry` saves it, and
/// everything else goes straight to the tables, where Row Level Security shows only the household's own.
struct SupabasePantryService: PantryService {
    private let client: SupabaseClient

    init(client: SupabaseClient) {
        self.client = client
    }

    func items() async throws -> [PantryItem] {
        let rows: [PantryItemRow] = try await client.from("pantry_item")
            .select("id, product_id, quantity, unit, level, expires_on, expiry_estimated, product(canonical_name, category)")
            .execute().value
        return rows.map(\.item)
    }

    func read(_ text: String, household: UUID, today: Day, language: String, isShoppingList: Bool) async throws -> [DraftItem] {
        do {
            let reply: PantryParseReply = try await client.functions.invoke(
                "pantry-parse",
                options: FunctionInvokeOptions(body: PantryParseBody(
                    household_id: household, text: text, locale: language, today: today, shopping_list: isShoppingList)))
            return reply.items.map(\.draft)
        } catch let FunctionsError.httpError(status, data) {
            let code = (try? JSONDecoder().decode(FunctionErrorBody.self, from: data))?.error
            throw AIFailure(status: status, code: code)
        } catch is DecodingError {
            throw AIFailure.unusableAnswer
        }
    }

    func change(_ changes: [PantryChange], batch: UUID, household: UUID) async throws -> Int {
        let rows: [PantryStockRow] = try await client.rpc("change_pantry", params: ChangePantryBody(
            p_household_id: household, p_batch_id: batch, changes: changes.map(PantryChangeBody.init))).execute().value
        return rows.count
    }

    func undo(batch: UUID) async throws {
        try await client.rpc("undo_pantry_changes", params: ["p_batch_id": batch]).execute()
    }

    func history(of id: PantryItem.ID) async throws -> [PantryEvent] {
        let rows: [PantryEventRow] = try await client.from("pantry_event")
            .select("id, reason, change, unit, level, unit_before, user_id, occurred_at, shopping_list_item_id")
            .eq("pantry_item_id", value: id).order("occurred_at", ascending: false).limit(10)
            .execute().value
        return rows.map(\.event)
    }

    func edit(_ id: PantryItem.ID, _ change: PantryEdit) async throws -> PantryStock {
        let row: PantryStockRow = try await client
            .rpc("edit_pantry_item", params: EditPantryItemBody(p_item_id: id, changes: change)).execute().value
        return row.stock
    }

    func delete(_ id: PantryItem.ID) async throws {
        try await client.from("pantry_item").delete().eq("id", value: id).execute()
    }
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

    private enum CodingKeys: CodingKey { case product, product_id }

    let productID: UUID
    let product: Product
    let row: PantryStockRow

    init(from decoder: Decoder) throws {
        row = try PantryStockRow(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        productID = try container.decode(UUID.self, forKey: .product_id)
        product = try container.decode(Product.self, forKey: .product)
    }

    var item: PantryItem {
        PantryItem(
            id: row.id, productID: productID, name: product.canonical_name, category: product.category, stock: row.stock)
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
    let shopping_list: Bool
}

struct PantryParseReply: Decodable {
    struct Item: Decodable {
        let name: String
        let action: PantryAction
        let quantity: Double?
        let unit: PantryUnit?
        let level: StockLevel?
        let expires_on: Day?
        let expiry_estimated: Bool
        let product: ProductMatch?

        var draft: DraftItem {
            DraftItem(
                action: action, name: name, amount: PantryAmount(quantity: quantity, unit: unit, level: level),
                expiresOn: expires_on, isEstimated: expiry_estimated, match: product)
        }
    }

    let items: [Item]
}

struct ChangePantryBody: Encodable {
    let p_household_id: UUID
    let p_batch_id: UUID
    let changes: [PantryChangeBody]
}

struct PantryChangeBody: Encodable {
    /// A `PantryAction`, or "cooked".
    let action: String
    var item_id: UUID?
    /// For an added food. Nil makes the backend look for a product with this name, or add one for the household.
    var product_id: UUID?
    var name: String?
    var quantity: Double?
    var unit: PantryUnit?
    var level: StockLevel?
    var expires_on: Day?
    var expiry_estimated: Bool?

    init(_ change: PantryChange) {
        switch change {
        case .add(let draft):
            action = PantryAction.add.rawValue
            product_id = draft.usesMatch ? draft.match?.id : nil
            name = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
            expires_on = draft.expiresOn
            expiry_estimated = draft.isEstimated
            setAmount(draft.amount)
        case .take(let id, let action, let amount):
            self.action = action.rawValue
            item_id = id
            if let amount { setAmount(amount) }
        case .set(let id, let amount):
            action = PantryAction.set.rawValue
            item_id = id
            setAmount(amount)
        case .cook(let id, let amount):
            action = "cooked"
            item_id = id
            setAmount(amount)
        }
    }

    private mutating func setAmount(_ amount: PantryAmount) {
        switch amount {
        case .quantity(let value, let unit): (quantity, self.unit) = (value, unit)
        case .level(let value): level = value
        }
    }
}

struct PantryEventRow: Decodable {
    let id: UUID
    let reason: PantryEvent.Reason
    let change: Double?
    let unit: PantryUnit?
    let level: StockLevel?
    let unit_before: PantryUnit?
    let user_id: UUID?
    let occurred_at: Date
    let shopping_list_item_id: UUID?

    var event: PantryEvent {
        PantryEvent(
            id: id, reason: reason, change: change, unit: unit, level: level, unitBefore: unit_before, userID: user_id,
            date: occurred_at, isFromList: shopping_list_item_id != nil)
    }
}
