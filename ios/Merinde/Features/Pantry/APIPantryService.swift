import Foundation

/// The pantry on our server ([addresses](../../../../docs/api.md#pantry)).
struct APIPantryService: PantryService {
    let client: APIClient

    func items() async throws -> [PantryItem] {
        let reply: PantryReply = try await client.call(.get, "v1/pantry")
        return reply.items.map(\.item)
    }

    func read(_ text: String, _ call: AICall, isShoppingList: Bool) async throws -> [DraftItem] {
        struct Body: Encodable {
            let text: String
            let shopping: Bool
        }
        struct Reply: Decodable { let items: [ReadItemRow] }
        let reply: Reply = try await client.ask("v1/ai/list", call, Body(text: text, shopping: isShoppingList))
        return reply.items.map(\.draft)
    }

    func stop(_ call: AICall) async throws -> Bool { try await client.stop(call) }

    func change(_ changes: [PantryChange], batch: UUID) async throws -> Int {
        let reply: PantryReply = try await client.call(
            .put, "v1/pantry/batches/\(batch)", body: ["changes": changes.map(PantryChangeBody.init)])
        return reply.items.count
    }

    func undo(batch: UUID) async throws -> Int {
        struct Reply: Decodable { let undone: Int }
        let reply: Reply = try await client.call(.delete, "v1/pantry/batches/\(batch)")
        return reply.undone
    }

    func history(of id: PantryItem.ID) async throws -> [PantryEvent] {
        struct Reply: Decodable { let events: [PantryEventRow] }
        let reply: Reply = try await client.call(.get, "v1/pantry/\(id)/events", query: [URLQueryItem(name: "limit", value: "10")])
        return reply.events.map(\.event)
    }

    func edit(_ id: PantryItem.ID, _ change: PantryEdit) async throws -> PantryStock {
        let row: PantryItemRow = try await client.call(.patch, "v1/pantry/\(id)", body: change)
        return row.stock
    }

    func delete(_ id: PantryItem.ID) async throws { try await client.run(.delete, "v1/pantry/\(id)") }
}

struct PantryReply: Decodable { let items: [PantryItemRow] }

struct PantryItemRow: Decodable {
    let id: UUID
    let product_id: UUID?
    let name: String
    let category: String?
    let allergens: [String]?
    let quantity: Double?
    let unit: PantryUnit?
    let level: StockLevel?
    let expires_on: Day?
    let expiry_estimated: Bool

    var stock: PantryStock {
        PantryStock(
            amount: PantryAmount(quantity: quantity, unit: unit, level: level), expiresOn: expires_on, isEstimated: expiry_estimated)
    }

    var item: PantryItem { PantryItem(id: id, productID: product_id, name: name, category: category, allergens: allergens ?? [], stock: stock) }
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

struct PantryChangeBody: Encodable {
    /// A `PantryAction`, or "cooked".
    let action: String
    var item_id: UUID?
    /// For an added food. Nil makes the server look for a product with this name, or add one for the household.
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
    let from_list: Bool

    var event: PantryEvent {
        PantryEvent(
            id: id, reason: reason, change: change, unit: unit, level: level, unitBefore: unit_before, userID: user_id,
            date: occurred_at, isFromList: from_list)
    }
}

private struct ReadItemRow: Decodable {
    let name: String
    let is_food: Bool
    let action: PantryAction
    let quantity: Double?
    let unit: PantryUnit?
    let level: StockLevel?
    let expires_on: Day?
    let expiry_estimated: Bool
    let product: ProductMatch?

    var draft: DraftItem {
        var draft = DraftItem(
            action: action, name: name, amount: PantryAmount(quantity: quantity, unit: unit, level: level), expiresOn: expires_on,
            isEstimated: expiry_estimated, match: product)
        draft.isFood = is_food
        return draft
    }
}
