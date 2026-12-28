import Foundation
import Supabase

/// What the app needs from the backend for the shopping list.
protocol ShoppingListService: Sendable {
    /// What still has to be bought.
    func openItems() async throws -> [ListItem]
    /// Adds each food once: one that is on the list already stays one row, and its amount only goes up.
    func add(_ foods: [NeededFood], household: UUID) async throws -> [ListAddition]
    func undo(_ additions: [ListAddition]) async throws
}

/// The list through `add_to_shopping_list` and the table, where Row Level Security shows only the household's own.
struct SupabaseShoppingListService: ShoppingListService {
    private let client: SupabaseClient

    init(client: SupabaseClient) {
        self.client = client
    }

    func openItems() async throws -> [ListItem] {
        let rows: [ListItemRow] = try await client.from("shopping_list_item")
            .select("id, product_id, name, quantity, unit").eq("checked", value: false)
            .order("created_at").execute().value
        return rows.map(\.item)
    }

    func add(_ foods: [NeededFood], household: UUID) async throws -> [ListAddition] {
        let rows: [ListAdditionRow] = try await client
            .rpc("add_to_shopping_list", params: AddToListBody(p_household_id: household, items: foods.map(AddToListBody.Item.init)))
            .execute().value
        return rows.map { ListAddition(id: $0.id, isNew: $0.added, previousQuantity: $0.previous_quantity) }
    }

    func undo(_ additions: [ListAddition]) async throws {
        try await client.from("shopping_list_item").delete().in("id", values: additions.filter(\.isNew).map(\.id)).execute()
        for addition in additions where !addition.isNew {
            try await client.from("shopping_list_item").update(["quantity": addition.previousQuantity])
                .eq("id", value: addition.id).execute()
        }
    }
}

struct ListItemRow: Decodable {
    let id: UUID
    let product_id: UUID?
    let name: String
    let quantity: Double?
    let unit: PantryUnit?

    var item: ListItem { ListItem(id: id, productID: product_id, name: name, quantity: quantity, unit: unit) }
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
