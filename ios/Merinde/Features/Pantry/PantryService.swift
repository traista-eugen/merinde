import Foundation

/// What the app needs from the backend for the pantry. `SupabasePantryService` is the real one;
/// tests use a fake.
protocol PantryService: Sendable {
    func items() async throws -> [PantryItem]
    /// Turns a typed or dictated list into items. Saves nothing. A shopping list may have more than food.
    func read(_ text: String, household: UUID, today: Day, language: String, isShoppingList: Bool) async throws -> [DraftItem]
    /// Saves all of them or none, and returns how many items it changed. The same batch again changes nothing,
    /// so it is safe to retry.
    @discardableResult
    func change(_ changes: [PantryChange], batch: UUID, household: UUID) async throws -> Int
    /// Takes a batch back; what others changed since stays.
    func undo(batch: UUID) async throws
    /// The latest changes first.
    func history(of id: PantryItem.ID) async throws -> [PantryEvent]
    /// Returns the item's stock as saved.
    func edit(_ id: PantryItem.ID, _ change: PantryEdit) async throws -> PantryStock
    /// For something that was never there; its history stays, without the item.
    func delete(_ id: PantryItem.ID) async throws
}
