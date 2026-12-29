import Foundation

/// What the app needs from the server for the pantry. `APIPantryService` is the real one;
/// tests use a fake.
protocol PantryService: AIService {
    func items() async throws -> [PantryItem]
    /// Turns a typed or dictated list into items. Saves nothing. A shopping list may have more than food.
    func read(_ text: String, _ call: AICall, isShoppingList: Bool) async throws -> [DraftItem]
    /// Saves all of them or none, and returns how many items it changed. The same batch again changes nothing,
    /// so it is safe to retry.
    @discardableResult
    func change(_ changes: [PantryChange], batch: UUID) async throws -> Int
    /// Takes a batch back; what others changed since stays. Returns how many changes it took back.
    @discardableResult
    func undo(batch: UUID) async throws -> Int
    /// The latest changes first.
    func history(of id: PantryItem.ID) async throws -> [PantryEvent]
    /// Returns the item's stock as saved.
    func edit(_ id: PantryItem.ID, _ change: PantryEdit) async throws -> PantryStock
    /// For something that was never there; its history stays, without the item.
    func delete(_ id: PantryItem.ID) async throws
}
