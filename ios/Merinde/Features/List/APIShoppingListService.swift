import Foundation

/// The shopping list on our server ([addresses](../../../../docs/api.md#shopping-list)).
struct APIShoppingListService: ShoppingListService {
    let client: APIClient

    func items() async throws -> [ListItem] {
        struct Reply: Decodable { let items: [ListItemRow] }
        let reply: Reply = try await client.call(.get, "v1/list")
        return reply.items.map(\.item)
    }

    func add(_ foods: [NeededFood]) async throws -> [ListAddition] {
        let reply: AdditionsBody = try await client.call(.post, "v1/list", body: ["items": foods.map(ListItemBody.init)])
        return reply.additions.map(\.addition)
    }

    func undo(_ additions: [ListAddition]) async throws {
        try await client.run(.post, "v1/list/undo", body: AdditionsBody(additions: additions.map(AdditionsBody.Row.init)))
    }

    func tick(_ ticks: [ListTick]) async throws -> Set<ListItem.ID> {
        struct Reply: Decodable {
            struct Row: Decodable {
                /// Nil for a tick without a usable id.
                let item_id: UUID?
                /// saved, outdated (a later tap won), gone (not on the list any more) or refused.
                let result: String
            }
            let ticks: [Row]
        }
        let reply: Reply = try await client.call(.post, "v1/list/ticks", body: TickBody(ticks, sentAt: Date()))
        return Set(reply.ticks.filter { $0.result == "refused" }.compactMap(\.item_id))
    }

    func setAmount(_ id: ListItem.ID, quantity: Double?, unit: PantryUnit?) async throws {
        let _: ListItemRow = try await client.call(.patch, "v1/list/\(id)", body: ListAmountBody(quantity: quantity, unit: unit))
    }

    func remove(_ id: ListItem.ID) async throws { try await client.run(.delete, "v1/list/\(id)") }

    func restore(_ item: ListItem) async throws {
        let food = NeededFood(name: item.name, productID: item.productID, quantity: item.quantity, unit: item.unit, isFood: item.saidToBeFood)
        let _: ListItemRow = try await client.call(.put, "v1/list/\(item.id)", body: ListItemBody(food))
    }

    func clear(_ ids: [ListItem.ID]) async throws { try await client.run(.post, "v1/list/clear", body: ["ids": ids]) }
}

struct ListItemRow: Decodable {
    let id: UUID
    let product_id: UUID?
    let name: String
    let quantity: Double?
    let unit: PantryUnit?
    let category: String?
    let is_food: Bool?
    let checked: Bool
    let checked_by: UUID?
    let checked_at: Date?
    let created_by: UUID?

    var item: ListItem {
        ListItem(
            id: id, productID: product_id, name: name, quantity: quantity, unit: unit, category: category, saidToBeFood: is_food,
            isTicked: checked, tickedBy: checked_by, tickedAt: checked_at, addedBy: created_by)
    }
}

struct ListItemBody: Encodable {
    let name: String
    let product_id: UUID?
    let quantity: Double?
    let unit: PantryUnit?
    let is_food: Bool?

    init(_ food: NeededFood) {
        name = food.name
        product_id = food.productID
        quantity = food.quantity
        unit = food.unit
        is_food = food.isFood
    }
}

/// Undo sends the additions back as they came.
struct AdditionsBody: Codable {
    struct Row: Codable {
        let id: UUID
        let added: Bool
        let quantity: Double?
        let previous_quantity: Double?

        init(_ addition: ListAddition) {
            (id, added, quantity, previous_quantity) = (addition.id, addition.isNew, addition.quantity, addition.previousQuantity)
        }

        var addition: ListAddition { ListAddition(id: id, isNew: added, quantity: quantity, previousQuantity: previous_quantity) }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(added, forKey: .added)
            try container.encode(quantity, forKey: .quantity)
            try container.encode(previous_quantity, forKey: .previous_quantity)
        }
    }

    let additions: [Row]
}

struct TickBody: Encodable {
    struct Tick: Encodable {
        let item_id: UUID
        let checked: Bool
        let at: Date
    }

    /// By the same clock as the ticks: the server only uses the time between them.
    let sent_at: Date
    let ticks: [Tick]

    init(_ ticks: [ListTick], sentAt: Date) {
        sent_at = sentAt
        self.ticks = ticks.map { Tick(item_id: $0.item, checked: $0.isTicked, at: $0.at) }
    }
}

private struct ListAmountBody: Encodable {
    let quantity: Double?
    let unit: PantryUnit?

    enum CodingKeys: CodingKey { case quantity, unit }

    /// Nil has to be sent, or the old amount would stay.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(quantity, forKey: .quantity)
        try container.encodeIfPresent(unit, forKey: .unit)
    }
}
