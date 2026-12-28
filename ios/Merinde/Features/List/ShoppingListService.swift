import Foundation
import Supabase

/// What the app needs from the backend for the shopping list.
protocol ShoppingListService: Sendable {
    /// The whole list, ticked items too, oldest first.
    func items() async throws -> [ListItem]
    /// Adds each food once: one that is on the list already stays one row, and its amount only goes up.
    func add(_ foods: [NeededFood], household: UUID) async throws -> [ListAddition]
    func undo(_ additions: [ListAddition]) async throws
    /// Per item the last change wins, whoever made it. Safe to send twice.
    func tick(_ ticks: [ListTick], household: UUID) async throws
    func setAmount(_ id: ListItem.ID, quantity: Double?, unit: PantryUnit?) async throws
    func remove(_ id: ListItem.ID) async throws
    /// Puts a removed item back.
    func restore(_ item: ListItem, household: UUID) async throws
    /// Removes those of the items that are ticked now.
    func clear(_ ids: [ListItem.ID]) async throws
}

enum ShoppingListError: Error {
    /// The backend won't take it, now or later.
    case refused
}

/// The list through its functions and the table, where Row Level Security shows only the household's own.
struct SupabaseShoppingListService: ShoppingListService {
    private let client: SupabaseClient

    init(client: SupabaseClient) {
        self.client = client
    }

    private var table: PostgrestQueryBuilder { client.from("shopping_list_item") }

    func items() async throws -> [ListItem] {
        let rows: [ListItemRow] = try await table
            .select("id, product_id, name, quantity, unit, category, checked, checked_by, checked_at, created_by")
            .order("created_at").order("id").execute().value
        return rows.map(\.item)
    }

    func add(_ foods: [NeededFood], household: UUID) async throws -> [ListAddition] {
        let rows: [ListAdditionRow] = try await client
            .rpc("add_to_shopping_list", params: AddToListBody(p_household_id: household, items: foods.map(AddToListBody.Item.init)))
            .execute().value
        return rows.map { ListAddition(id: $0.id, isNew: $0.added, previousQuantity: $0.previous_quantity) }
    }

    func undo(_ additions: [ListAddition]) async throws {
        try await table.delete().in("id", values: additions.filter(\.isNew).map(\.id)).execute()
        for addition in additions where !addition.isNew {
            try await table.update(["quantity": addition.previousQuantity]).eq("id", value: addition.id).execute()
        }
    }

    func tick(_ ticks: [ListTick], household: UUID) async throws {
        do {
            try await client.rpc("tick_shopping_items", params: TickBody(household, ticks, sentAt: Date())).execute()
        } catch let error as PostgrestError where ["42501", "22023"].contains(error.code) {
            throw ShoppingListError.refused
        }
    }

    func setAmount(_ id: ListItem.ID, quantity: Double?, unit: PantryUnit?) async throws {
        try await table.update(ListAmountBody(quantity: quantity, unit: unit)).eq("id", value: id).execute()
    }

    func remove(_ id: ListItem.ID) async throws {
        try await table.delete().eq("id", value: id).execute()
    }

    func restore(_ item: ListItem, household: UUID) async throws {
        try await table.insert(ListItemBody(
            id: item.id, household_id: household, product_id: item.productID, name: item.name, quantity: item.quantity, unit: item.unit))
            .execute()
    }

    func clear(_ ids: [ListItem.ID]) async throws {
        try await table.delete().in("id", values: ids).eq("checked", value: true).execute()
    }
}

struct ListItemRow: Decodable {
    let id: UUID
    let product_id: UUID?
    let name: String
    let quantity: Double?
    let unit: PantryUnit?
    let category: String?
    let checked: Bool
    let checked_by: UUID?
    let checked_at: Date?
    let created_by: UUID?

    var item: ListItem {
        ListItem(
            id: id, productID: product_id, name: name, quantity: quantity, unit: unit, category: category, isTicked: checked,
            tickedBy: checked_by, tickedAt: checked_at, addedBy: created_by)
    }
}

struct ListAdditionRow: Decodable {
    let id: UUID
    let added: Bool
    let previous_quantity: Double?
}

struct AddToListBody: Encodable {
    struct Item: Encodable {
        let name: String
        let product_id: UUID?
        let quantity: Double?
        let unit: PantryUnit?

        init(_ food: NeededFood) {
            name = food.name
            product_id = food.productID
            quantity = food.quantity
            unit = food.unit
        }
    }

    let p_household_id: UUID
    let items: [Item]
}

struct TickBody: Encodable {
    struct Tick: Encodable {
        let item_id: UUID
        let checked: Bool
        let at: String
    }

    let p_household_id: UUID
    let ticks: [Tick]
    let p_sent_at: String

    init(_ household: UUID, _ ticks: [ListTick], sentAt: Date) {
        // Both with milliseconds: the backend takes the time between them.
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        p_household_id = household
        self.ticks = ticks.map { Tick(item_id: $0.item, checked: $0.isTicked, at: $0.at.formatted(style)) }
        p_sent_at = sentAt.formatted(style)
    }
}

private struct ListItemBody: Encodable {
    let id: UUID
    let household_id: UUID
    let product_id: UUID?
    let name: String
    let quantity: Double?
    let unit: PantryUnit?
}

private struct ListAmountBody: Encodable {
    let quantity: Double?
    let unit: PantryUnit?

    enum CodingKeys: CodingKey { case quantity, unit }

    /// Nil has to be sent, or the old amount would stay.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(quantity, forKey: .quantity)
        try container.encode(unit, forKey: .unit)
    }
}
