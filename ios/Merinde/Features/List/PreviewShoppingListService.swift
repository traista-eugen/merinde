#if DEBUG
import Foundation

/// A made-up shopping list for SwiftUI previews and sample mode (`SampleMode`). Debug builds only.
actor PreviewShoppingListService: ShoppingListService {
    private var saved: [ListItem] = []

    func openItems() async throws -> [ListItem] { saved }

    func add(_ foods: [NeededFood], household: UUID) async throws -> [ListAddition] {
        try await Task.sleep(for: .milliseconds(300))
        return foods.compactMap { food in
            guard !saved.contains(where: { PantryMatch.key($0.name) == PantryMatch.key(food.name) }) else { return nil }
            let item = ListItem(id: UUID(), productID: food.productID, name: food.name, quantity: food.quantity, unit: food.unit)
            saved.append(item)
            return ListAddition(id: item.id, isNew: true, previousQuantity: nil)
        }
    }

    func undo(_ additions: [ListAddition]) async throws {
        saved.removeAll { item in additions.contains { $0.id == item.id } }
    }
}
#endif
