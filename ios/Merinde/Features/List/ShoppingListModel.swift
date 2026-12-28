import Foundation
import Observation

/// Owns the household's shopping list.
@MainActor
@Observable
final class ShoppingListModel {
    /// What still has to be bought.
    private(set) var items: [ListItem] = []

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

    func contains(_ name: String, productID: UUID?) -> Bool {
        let key = PantryMatch.key(name)
        return items.contains { ($0.productID != nil && $0.productID == productID) || PantryMatch.key($0.name) == key }
    }

    /// Adds the foods and offers Undo, or to try again when they couldn't be saved.
    func add(_ foods: [NeededFood], household: UUID, toasts: ToastCenter) async {
        do {
            let additions = try await service.add(foods, household: household)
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
