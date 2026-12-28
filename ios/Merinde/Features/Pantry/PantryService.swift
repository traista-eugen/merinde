import Foundation

/// What the app needs from the backend for the pantry. `SupabasePantryService` is the real one;
/// tests use a fake.
protocol PantryService: Sendable {
    func items() async throws -> [PantryItem]
    /// Turns a typed or dictated list into items. Saves nothing.
    func read(_ text: String, household: UUID, today: Day, language: String) async throws -> [DraftItem]
    /// Saves all of them or none, and returns their ids in the same order.
    func add(_ drafts: [DraftItem], household: UUID) async throws -> [PantryItem.ID]
    /// Takes back items that were just added, with their "bought" history.
    func undoAdd(_ ids: [PantryItem.ID]) async throws
}
