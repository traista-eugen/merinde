import Foundation
import Observation

/// Owns the household's shopping list.
@MainActor
@Observable
final class ShoppingListModel {
    /// What still has to be bought.
    private(set) var items: [ListItem] = []

    /// The most the backend takes at once.
    private static let batch = 60

    @ObservationIgnored private let service: any ShoppingListService
    /// Counts sign-outs, so answers that arrive after one are dropped.
    @ObservationIgnored private var resetCount = 0

    init(service: any ShoppingListService) {
        self.service = service
    }

    /// A failed load keeps what was there; adding checks the list again on the backend anyway.
    func load() async {
        let generation = resetCount
        if let latest = try? await service.openItems(), generation == resetCount { items = latest }
    }

    func contains(_ name: String, productID: UUID?) -> Bool { item(for: name, productID: productID) != nil }

    /// The food on the list, also as "ou" for "ouă".
    private func item(for name: String, productID: UUID?) -> ListItem? {
        let words = FoodName.words(name)
        return items.first { $0.productID != nil && $0.productID == productID } ?? items.first { FoodName.words($0.name) == words }
    }

    /// Whether the list has it already, and as much as is needed.
    func covers(_ food: NeededFood) -> Bool {
        guard let item = item(for: food.name, productID: food.productID) else { return false }
        guard let there = item.quantity, let quantity = food.quantity, let unit = food.unit,
            let needed = unit.convert(quantity, to: item.unit ?? .pc)
        else { return true }
        return needed <= there + 0.001
    }

    /// Adds the foods and offers Undo, or to try again when they couldn't be saved.
    func add(_ foods: [NeededFood], household: UUID, toasts: ToastCenter) async {
        do {
            // By the name on the list, so that it stays one row.
            let named = foods.map { food in
                var food = food
                if let item = item(for: food.name, productID: food.productID) { food.name = item.name }
                return food
            }
            var additions: [ListAddition] = []
            for start in stride(from: 0, to: named.count, by: Self.batch) {
                additions += try await service.add(Array(named[start..<min(start + Self.batch, named.count)]), household: household)
            }
            await load()
            guard !additions.isEmpty else {
                return toasts.show(String(localized: "Already on the list"), actionTitle: String(localized: "OK")) {}
            }
            toasts.show(String(localized: "Added \(additions.count) to the list"), actionTitle: String(localized: "Undo")) {
                Task { await self.undo(additions, toasts: toasts) }
            }
        } catch {
            toasts.show(String(localized: "Couldn't add to the list"), actionTitle: String(localized: "Try again")) {
                Task { await self.add(foods, household: household, toasts: toasts) }
            }
        }
    }

    private func undo(_ additions: [ListAddition], toasts: ToastCenter) async {
        do {
            try await service.undo(additions)
        } catch {
            toasts.show(String(localized: "Couldn't undo"), actionTitle: String(localized: "Try again")) {
                Task { await self.undo(additions, toasts: toasts) }
            }
        }
        await load()
    }

    /// Back to the start when the person signs out.
    func reset() {
        resetCount += 1
        items = []
    }
}
