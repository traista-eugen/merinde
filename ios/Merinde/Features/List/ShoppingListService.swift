import Foundation

/// What the app needs from the server for the shopping list. `APIShoppingListService` is the real one;
/// tests use a fake.
protocol ShoppingListService: Sendable {
    /// The whole list, ticked items too, oldest first.
    func items() async throws -> [ListItem]
    /// Adds each food once: one that is on the list already stays one row, and its amount only goes up.
    func add(_ foods: [NeededFood]) async throws -> [ListAddition]
    /// Leaves alone what was ticked or changed since.
    func undo(_ additions: [ListAddition]) async throws
    /// Per item the last change wins, whoever made it. Safe to send twice. At most `ShoppingListModel.maxTicks` at
    /// once. With an answer the phone can forget them all; it names the items whose tick the server can't use.
    func tick(_ ticks: [ListTick]) async throws -> Set<ListItem.ID>
    func setAmount(_ id: ListItem.ID, quantity: Double?, unit: PantryUnit?) async throws
    func remove(_ id: ListItem.ID) async throws
    /// Puts a removed item back.
    func restore(_ item: ListItem) async throws
    /// Removes those of the items that are ticked now.
    func clear(_ ids: [ListItem.ID]) async throws
}
