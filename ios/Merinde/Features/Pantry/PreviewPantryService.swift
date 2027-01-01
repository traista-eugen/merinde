#if DEBUG
import Foundation

/// A made-up pantry for SwiftUI previews and sample mode (`SampleMode`). Reads a list by its commas and
/// numbers; "out of", "threw away" and "only … left" work too. "fail" doesn't read, "nothing" finds no food. Debug builds only.
actor PreviewPantryService: PantryService {
    private var saved: [PantryItem]
    private var undo: [UUID: [PantryItem]] = [:]
    private let delay: Duration

    init(empty: Bool = false, delay: Duration = .seconds(2)) {
        saved = empty ? [] : Self.samples
        self.delay = delay
    }

    func items() async throws -> [PantryItem] { saved }

    func read(_ text: String, _ call: AICall, isShoppingList: Bool) async throws -> [DraftItem] {
        try await Task.sleep(for: delay)
        if text.lowercased().contains("fail") { throw AIFailure.interrupted }
        if text.lowercased().contains("nothing") { return [] }
        return text.split(whereSeparator: { $0 == "," || $0.isNewline }).enumerated().map { index, part in
            var part = part.trimmingCharacters(in: .whitespaces)
            var action = PantryAction.add
            for (start, kind) in [
                ("out of ", PantryAction.used), ("nu mai avem ", .used), ("threw away ", .thrownAway), ("am aruncat ", .thrownAway),
                ("only ", .set), ("doar ", .set),
            ] where part.lowercased().hasPrefix(start) {
                part = String(part.dropFirst(start.count))
                action = kind
            }
            var words = part.split(separator: " ").map(String.init)
            var amount = PantryAmount.level(action.takesOut ? .out : .have)
            if let value = words.first.flatMap(Amount.parse) {
                words.removeFirst()
                let unit = words.count > 1 ? PantryUnit(rawValue: words[0].lowercased()) : nil
                if unit != nil { words.removeFirst() }
                amount = .quantity(value, unit ?? .pc)
            }
            let name = words.joined(separator: " ")
            let isSourCream = ["smântână", "smantana", "sour cream"].contains(name.lowercased())
            return DraftItem(
                action: action, name: name.prefix(1).uppercased() + name.dropFirst(), amount: amount,
                expiresOn: action == .add ? call.today.adding(days: [21, 400, 4, 9][index % 4]) : nil, isEstimated: action == .add,
                match: isSourCream ? ProductMatch(id: UUID(), name: "\(name.capitalized) 20%", score: 0.7) : nil)
        }
    }

    func stop(_ call: AICall) async throws -> Bool { true }

    func change(_ changes: [PantryChange], batch: UUID) async throws -> Int {
        try await Task.sleep(for: .milliseconds(500))
        undo[batch] = saved
        for change in changes {
            switch change {
            case .add(let draft):
                saved.append(PantryItem(
                    id: UUID(), name: draft.title, amount: draft.amount, expiresOn: draft.expiresOn, isEstimated: draft.isEstimated))
            case .set(let id, let amount): set(id) { _ in amount }
            case .take(let id, _, let part): take(part, of: id)
            case .cook(let id, let amount): take(amount, of: id)
            }
        }
        return changes.count
    }

    /// Ticked on the sample shopping list, and unticked.
    func stock(_ item: ListItem) {
        saved.append(PantryItem(
            id: item.id, name: item.name, category: item.category,
            amount: PantryAmount(quantity: item.quantity, unit: item.unit, level: .have), expiresOn: Day().adding(days: 7), isEstimated: true))
    }

    func unstock(_ id: ListItem.ID) { saved.removeAll { $0.id == id } }

    private func take(_ part: PantryAmount?, of id: PantryItem.ID) {
        set(id) { now in
            guard case .quantity(let value, let unit) = now else { return .level(.out) }
            guard case .quantity(let less, let other) = part else { return .quantity(0, unit) }
            return .quantity(max(0, value - (other.convert(less, to: unit) ?? 0)), unit)
        }
    }

    func undo(batch: UUID) async throws -> Int {
        guard let before = undo.removeValue(forKey: batch) else { return 0 }
        saved = before
        return 1
    }

    func history(of id: PantryItem.ID) async throws -> [PantryEvent] {
        guard let item = saved.first(where: { $0.id == id }), case .quantity(let value, let unit) = item.amount else { return [] }
        let first = PantryEvent(
            id: UUID(), reason: .bought, change: max(value, 1) * 2, unit: unit, level: nil, unitBefore: nil, userID: nil,
            date: .now.addingTimeInterval(-200_000))
        let last = PantryEvent(
            id: UUID(), reason: .used, change: -(max(value, 1) * 2 - value), unit: unit, level: nil, unitBefore: unit, userID: nil,
            date: .now.addingTimeInterval(-90_000))
        return [last, first]
    }

    private func set(_ id: PantryItem.ID, _ change: (PantryAmount) -> PantryAmount) {
        if let index = saved.firstIndex(where: { $0.id == id }) { saved[index].stock.amount = change(saved[index].amount) }
    }

    func edit(_ id: PantryItem.ID, _ change: PantryEdit) async throws -> PantryStock {
        try await Task.sleep(for: .milliseconds(300))
        guard let index = saved.firstIndex(where: { $0.id == id }) else { throw URLError(.fileDoesNotExist) }
        var stock = change.applied(to: saved[index].stock)
        if change.expiry == .unknown, saved[index].category != nil { (stock.expiresOn, stock.isEstimated) = (Day().adding(days: 6), true) }
        saved[index].stock = stock
        return stock
    }

    func delete(_ id: PantryItem.ID) async throws { saved.removeAll { $0.id == id } }

    static let samples: [PantryItem] = {
        let ro = AppLocale.language == "ro", today = Day()
        func item(_ en: String, _ name: String, _ amount: PantryAmount, _ days: Int?, estimated: Bool = false, category: String? = nil, _ allergens: [String] = []) -> PantryItem {
            PantryItem(
                id: UUID(), productID: PreviewPriceService.product(ro ? name : en), name: ro ? name : en, category: category,
                allergens: allergens, amount: amount,
                expiresOn: days.map { today.adding(days: $0) }, isEstimated: estimated)
        }
        return [
            item("Yogurt", "Iaurt", .quantity(1, .pc), -1, ["milk"]),
            item("Spinach", "Spanac", .quantity(500, .g), 1, estimated: true, category: "vegetables_fresh"),
            item("Chicken breast", "Piept de pui", .quantity(600, .g), 2, estimated: true),
            item("Telemea cheese", "Telemea", .quantity(100, .g), 6, estimated: true, ["milk", "peanuts"]),
            item("Milk", "Lapte", .level(.have), 5, estimated: true, ["milk"]),
            item("Eggs", "Ouă", .quantity(6, .pc), 21, estimated: true, ["eggs"]),
            item("Rice", "Orez", .quantity(0.5, .kg), 400, estimated: true),
            item("Salt", "Sare", .level(.have), nil),
            item("Sunflower oil", "Ulei de floarea-soarelui", .level(.low), nil),
            item("Paprika", "Boia", .level(.out), nil),
            item("Butter", "Unt", .quantity(0, .g), 10, ["milk"]),
        ]
    }()
}
#endif
