import Foundation

/// A rough amount, for food without a number: enough, little left, gone.
enum StockLevel: String, Codable, CaseIterable, Sendable {
    case have, low, out
}

enum PantryUnit: String, Codable, CaseIterable, Sendable {
    case pc, g, kg, ml, l
}

enum PantryAmount: Hashable, Sendable {
    case quantity(Double, PantryUnit)
    case level(StockLevel)

    /// The backend stores one or the other, never both.
    init(quantity: Double?, unit: PantryUnit?, level: StockLevel?) {
        if let quantity { self = .quantity(quantity, unit ?? .pc) } else { self = .level(level ?? .have) }
    }

    /// Something to put in the pantry. The backend keeps three decimals.
    var canBeAdded: Bool {
        if case .quantity(let value, _) = self { return (0.001...999_999).contains(value) }
        return true
    }

    /// How much there is now, which may be nothing.
    var canBeSet: Bool {
        if case .quantity(let value, _) = self { return (0...999_999).contains(value) }
        return true
    }

    var isOut: Bool {
        switch self {
        case .quantity(let value, _): value <= 0
        case .level(let level): level == .out
        }
    }
}

struct PantryItem: Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    /// The catalogue's slug, such as "dairy_fresh"; nil for foods the household named itself.
    let category: String?
    var stock: PantryStock

    var amount: PantryAmount { stock.amount }
    var expiresOn: Day? { stock.expiresOn }
    var isEstimated: Bool { stock.isEstimated }

    init(id: UUID, name: String, category: String? = nil, stock: PantryStock) {
        self.id = id
        self.name = name
        self.category = category
        self.stock = stock
    }

    init(id: UUID, name: String, category: String? = nil, amount: PantryAmount, expiresOn: Day?, isEstimated: Bool) {
        self.init(
            id: id, name: name, category: category,
            stock: PantryStock(amount: amount, expiresOn: expiresOn, isEstimated: isEstimated))
    }
}

/// A catalogue product the backend thinks an item is.
struct ProductMatch: Decodable, Equatable, Sendable {
    let id: UUID
    let name: String
    /// 0.5 to 1; 1 is the same name, ignoring case and diacritics.
    let score: Double
}

/// One food read from the typed or dictated list, to check before it is saved.
struct DraftItem: Identifiable, Equatable, Sendable {
    let id: UUID
    /// What the person called it.
    private(set) var name: String
    var amount: PantryAmount
    private(set) var expiresOn: Day?
    /// The date is a guess, not one the person gave.
    private(set) var isEstimated: Bool
    private(set) var match: ProductMatch?
    /// False when the person says it is something else than `match`.
    var usesMatch: Bool

    static let maxNameLength = 80

    init(
        id: UUID = UUID(), name: String, amount: PantryAmount, expiresOn: Day? = nil, isEstimated: Bool = false,
        match: ProductMatch? = nil
    ) {
        self.id = id
        self.name = name
        self.amount = amount
        self.expiresOn = expiresOn
        self.isEstimated = isEstimated
        self.match = match
        usesMatch = match != nil
    }

    /// What it will be called in the pantry.
    var title: String { usesMatch ? match?.name ?? name : name }

    /// Close to a known product but not the same name, so the person picks.
    var needsChoice: Bool { match.map { $0.score < 1 } ?? false }

    var isValid: Bool { hasValidName && hasValidAmount }

    var hasValidName: Bool {
        (1...Self.maxNameLength).contains(title.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count)
    }

    var hasValidAmount: Bool { amount.canBeAdded }

    /// Another name is another food, so the match goes; saving looks for a product with the new name.
    mutating func rename(_ newName: String) {
        guard newName != title else { return }
        name = newName
        match = nil
        usesMatch = false
    }

    /// A date the person picks is not an estimate any more.
    mutating func setExpiry(_ day: Day?) {
        guard day != expiresOn else { return }
        expiresOn = day
        isEstimated = false
    }
}

/// The pantry's sections, in the order they show ([Pantry](../../../../docs/design/pantry-plan-list.md#pantry-tab-root)).
enum PantrySection: CaseIterable, Identifiable {
    case useSoon, thisWeek, later, staples, out

    var id: Self { self }

    /// Food without a number (salt, oil) is a staple, unless it goes bad within the week.
    static func of(_ item: PantryItem, today: Day) -> PantrySection {
        let days = item.expiresOn?.days(since: today)
        let isThisWeek = days.map { $0 <= 7 } ?? false
        if case .level = item.amount, !isThisWeek { return .staples }
        if item.amount.isOut { return .out }
        guard let days else { return .later }
        return days <= 2 ? .useSoon : days <= 7 ? .thisWeek : .later
    }

    static func sort(_ items: [PantryItem], today: Day) -> [(section: PantrySection, items: [PantryItem])] {
        let groups = Dictionary(grouping: items) { of($0, today: today) }
        return allCases.compactMap { section in
            guard let found = groups[section] else { return nil }
            return (section, found.sorted { a, b in
                // No date goes last; the same date goes by name.
                switch (a.expiresOn, b.expiresOn) {
                case (let x?, let y?) where x != y: x < y
                case (nil, _?): false
                case (_?, nil): true
                default: a.name.localizedStandardCompare(b.name) == .orderedAscending
                }
            })
        }
    }
}
