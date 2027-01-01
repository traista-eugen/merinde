#if DEBUG
import Foundation

/// A made-up shopping list for SwiftUI previews and sample mode (`SampleMode`). Debug builds only.
actor PreviewShoppingListService: ShoppingListService {
    private static let ioana = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!

    private var saved: [ListItem]
    private var changes: [ListItem.ID: Date] = [:]

    private let pantry: PreviewPantryService?

    init(empty: Bool = false, pantry: PreviewPantryService? = nil) {
        self.pantry = pantry
        saved = empty ? [] : Self.samples
    }

    func items() async throws -> [ListItem] {
        try checkOnline()
        return saved
    }

    private func checkOnline() throws {
        if UserDefaults.standard.bool(forKey: "sampleOffline") { throw URLError(.notConnectedToInternet) }
    }

    func add(_ foods: [NeededFood]) async throws -> [ListAddition] {
        try await Task.sleep(for: .milliseconds(300))
        return foods.compactMap { food in
            guard !saved.contains(where: { !$0.isTicked && PantryMatch.key($0.name) == PantryMatch.key(food.name) }) else { return nil }
            return ListAddition(id: insert(food, by: PreviewHouseholdService.me), isNew: true, previousQuantity: nil)
        }
    }

    private func insert(_ food: NeededFood, by user: UUID) -> ListItem.ID {
        let item = ListItem(
            id: UUID(), productID: food.productID, name: food.name, quantity: food.quantity, unit: food.unit, category: Self.category(food.name),
            addedBy: user)
        saved.append(item)
        return item.id
    }

    func undo(_ additions: [ListAddition]) async throws {
        saved.removeAll { item in additions.contains { $0.id == item.id } }
    }

    @discardableResult
    func tick(_ ticks: [ListTick]) async throws -> Set<ListItem.ID> {
        try checkOnline()
        try await Task.sleep(for: .milliseconds(300))
        for tick in ticks where changes[tick.item].map({ $0 <= tick.at }) ?? true {
            guard let index = saved.firstIndex(where: { $0.id == tick.item }) else { continue }
            changes[tick.item] = tick.at
            guard saved[index].isTicked != tick.isTicked else { continue }
            saved[index].apply(tick)
            let item = saved[index]
            if item.isTicked, item.isFood { await pantry?.stock(item) } else { await pantry?.unstock(item.id) }
        }
        return []
    }

    func setAmount(_ id: ListItem.ID, quantity: Double?, unit: PantryUnit?) async throws {
        try checkOnline()
        guard let index = saved.firstIndex(where: { $0.id == id }) else { return }
        (saved[index].quantity, saved[index].unit) = (quantity, unit)
    }

    func remove(_ id: ListItem.ID) async throws { saved.removeAll { $0.id == id } }
    func restore(_ item: ListItem) async throws { saved.append(item) }
    func clear(_ ids: [ListItem.ID]) async throws { saved.removeAll { $0.isTicked && ids.contains($0.id) } }

    /// Ioana, on her own phone: adds bananas, then ticks the first item still open.
    func ioanaAdds() {
        _ = insert(NeededFood(name: AppLocale.language == "ro" ? "Banane" : "Bananas", quantity: 1, unit: .kg), by: Self.ioana)
    }

    func ioanaTicks() async throws {
        guard let item = saved.first(where: { !$0.isTicked }) else { return }
        try await tick([ListTick(item: item.id, isTicked: true, at: Date(), by: Self.ioana)])
    }

    private static func category(_ name: String) -> String? {
        let name = PantryMatch.key(name)
        return [
            ("lapte", "dairy_fresh"), ("milk", "dairy_fresh"), ("iaurt", "dairy_fresh"), ("yogurt", "dairy_fresh"), ("oua", "eggs"), ("egg", "eggs"),
            ("paine", "bread"), ("bread", "bread"), ("banan", "fruit_fresh"), ("rosii", "vegetables_fresh"), ("tomato", "vegetables_fresh"),
            ("ceapa", "vegetables_root"), ("onion", "vegetables_root"), ("faina", "dry_goods"), ("flour", "dry_goods"), ("pui", "meat_fresh"),
            ("chicken", "meat_fresh"), ("sare", "spices"), ("salt", "spices"),
        ].first { name.contains($0.0) }?.1
    }

    private static let samples: [ListItem] = {
        let ro = AppLocale.language == "ro", me = PreviewHouseholdService.me
        func item(_ en: String, _ name: String, _ category: String?, _ quantity: Double? = nil, _ unit: PantryUnit? = nil, tickedBy: UUID? = nil) -> ListItem {
            ListItem(
                id: UUID(), productID: PreviewPriceService.product(ro ? name : en), name: ro ? name : en, quantity: quantity, unit: unit,
                category: category, isTicked: tickedBy != nil, tickedBy: tickedBy, tickedAt: tickedBy.map { _ in Date().addingTimeInterval(-300) }, addedBy: me)
        }
        return [
            item("Tomatoes", "Roșii", "vegetables_fresh", 500, .g),
            item("Onions", "Ceapă", "vegetables_root", 3, .pc),
            item("Milk", "Lapte", "dairy_fresh", 2, .l),
            item("Sour cream 20%", "Smântână 20%", "dairy_fresh", 400, .g),
            item("Wholemeal bread", "Pâine integrală", "bread"),
            item("Chicken breast", "Piept de pui", "meat_fresh", 600, .g),
            item("Flour", "Făină", "dry_goods", 1, .kg),
            item("Dishwasher tablets", "Tablete pentru mașina de vase", "non_food"),
            item("Eggs", "Ouă", "eggs", 10, .pc, tickedBy: ioana),
            item("Parsley", "Pătrunjel", "vegetables_fresh", nil, nil, tickedBy: me),
        ]
    }()
}

/// Sample mode started with `-sampleLive YES`: Ioana shops along, a few seconds after the start.
struct PreviewLiveUpdates: LiveUpdates {
    let list: PreviewShoppingListService

    func events() -> AsyncStream<LiveEvent> {
        AsyncStream { continuation in
            continuation.yield(.connected)
            guard UserDefaults.standard.bool(forKey: "sampleLive") else { return }
            let task = Task {
                try await Task.sleep(for: .seconds(6))
                await list.ioanaAdds()
                continuation.yield(.changed(.list))
                try await Task.sleep(for: .seconds(6))
                try await list.ioanaTicks()
                continuation.yield(.changed(.list))
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
#endif
