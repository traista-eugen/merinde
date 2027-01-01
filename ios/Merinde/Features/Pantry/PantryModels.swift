import Foundation

/// A rough amount, for food without a number: enough, little left, gone.
enum StockLevel: String, Codable, CaseIterable, Sendable {
    case have, low, out
}

enum PantryUnit: String, Codable, CaseIterable, Sendable {
    case pc, g, kg, ml, l
}

enum PantryAmount: Codable, Hashable, Sendable {
    case quantity(Double, PantryUnit)
    case level(StockLevel)

    /// The backend stores one or the other, never both.
    init(quantity: Double?, unit: PantryUnit?, level: StockLevel?) {
        if let quantity { self = .quantity(quantity, unit ?? .pc) } else { self = .level(level ?? .have) }
    }

    /// A field with nothing readable in it. Never valid, unlike zero.
    static func unreadable(_ unit: PantryUnit) -> PantryAmount { .quantity(-1, unit) }
    var isUnreadable: Bool { if case .quantity(let value, _) = self { value < 0 } else { false } }

    /// What to start with for food that is tracked roughly now and gets an amount again: the last one, else an
    /// empty field in the unit it had or its kind of food usually has.
    static func exactStart(last: PantryAmount?, history: [PantryEvent], category: String?) -> PantryAmount {
        if let last { return last }
        let before = history.lazy.compactMap { $0.unit ?? $0.unitBefore }.first
        let usual: PantryUnit = switch category {
        case "dry_goods", "spices", "coffee_tea", "meat_fresh", "fish_fresh", "cheese_soft", "cheese_hard": .g
        case "oils_condiments", "drinks": .ml
        default: .pc
        }
        return .unreadable(before ?? usual)
    }

    var isLevel: Bool { if case .level = self { true } else { false } }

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

struct PantryItem: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let productID: UUID?
    let name: String
    /// The catalogue's slug, such as "dairy_fresh"; nil for foods the household named itself.
    let category: String?
    /// The product's, and those that a receipt named.
    let allergens: [String]
    var stock: PantryStock

    var amount: PantryAmount { stock.amount }
    var expiresOn: Day? { stock.expiresOn }
    var isEstimated: Bool { stock.isEstimated }

    init(id: UUID, productID: UUID? = nil, name: String, category: String? = nil, allergens: [String] = [], stock: PantryStock) {
        self.id = id
        self.productID = productID
        self.name = name
        self.category = category
        self.allergens = allergens
        self.stock = stock
    }

    init(
        id: UUID, productID: UUID? = nil, name: String, category: String? = nil, allergens: [String] = [], amount: PantryAmount,
        expiresOn: Day?, isEstimated: Bool
    ) {
        self.init(
            id: id, productID: productID, name: name, category: category, allergens: allergens,
            stock: PantryStock(amount: amount, expiresOn: expiresOn, isEstimated: isEstimated))
    }

    /// The phone keeps items with what is being cooked. One that an older version wrote has no allergens.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try values.decode(UUID.self, forKey: .id), productID: try values.decodeIfPresent(UUID.self, forKey: .productID),
            name: try values.decode(String.self, forKey: .name), category: try values.decodeIfPresent(String.self, forKey: .category),
            allergens: try values.decodeIfPresent([String].self, forKey: .allergens) ?? [], stock: try values.decode(PantryStock.self, forKey: .stock))
    }
}

/// A catalogue product the backend thinks an item is.
struct ProductMatch: Decodable, Equatable, Sendable {
    let id: UUID
    let name: String
    /// 0.5 to 1; 1 is the same name, ignoring case and diacritics.
    let score: Double
}

/// One change read from the typed or dictated list, to check before it is saved.
struct DraftItem: Identifiable, Equatable, Sendable {
    let id: UUID
    /// What the person called it.
    private(set) var name: String
    private(set) var action: PantryAction
    /// How much came in, went or is left. A level means all of it when the food is gone.
    var amount: PantryAmount
    private(set) var expiresOn: Day?
    /// The date is a guess, not one the person gave.
    private(set) var isEstimated: Bool
    private(set) var match: ProductMatch?
    /// False when the person says it is something else than `match`.
    var usesMatch: Bool
    /// False only on a shopping list, which may have more than food.
    var isFood = true
    /// The food in the pantry this is about, unless it is added.
    var target: PantryItem? { didSet { fitAmount() } }
    /// What in the pantry it could be about.
    private(set) var candidates: [PantryItem] = []

    static let maxNameLength = 80

    init(
        id: UUID = UUID(), action: PantryAction = .add, name: String, amount: PantryAmount, expiresOn: Day? = nil, isEstimated: Bool = false,
        match: ProductMatch? = nil
    ) {
        self.id = id
        self.action = action
        self.name = name
        self.amount = amount
        self.expiresOn = expiresOn
        self.isEstimated = isEstimated
        self.match = match
        usesMatch = match != nil
    }

    /// What it will be called in the pantry.
    var title: String {
        if action != .add, let target { return target.name }
        return usesMatch ? match?.name ?? name : name
    }

    /// Close to a known product but not the same name, or about one of several foods, so the person picks.
    var needsChoice: Bool {
        action == .add ? match.map { $0.score < 1 } ?? false : candidates.count > 1 || isUnsure
    }

    /// The pantry has only food with another name: "unt de arahide" and there is butter.
    var isUnsure: Bool {
        action != .add && !candidates.isEmpty && !candidates.contains { item in
            PantryMatch.key(item.name) == PantryMatch.key(name)
                || (match?.score == 1 && item.productID != nil && item.productID == match?.id)
        }
    }

    var isValid: Bool { hasValidName && hasValidAmount }

    /// Nil when the food isn't in the pantry, so there is nothing to change.
    var change: PantryChange? {
        if action == .add { return .add(self) }
        guard let target else { return nil }
        if action == .set { return .set(target.id, amount) }
        if case .level = amount { return .take(target.id, action, nil) }
        return .take(target.id, action, amount)
    }

    /// Finds what it is about in the pantry. "2 eggs left" with no eggs there adds them.
    mutating func look(in items: [PantryItem]) {
        let found = PantryMatch.find(name, productID: match?.id, in: items)
        let inStock = found.filter { !$0.amount.isOut }
        candidates = inStock.isEmpty && action == .set ? found : inStock
        target = candidates.first
        if action == .set, target == nil { action = .add }
    }

    /// The pantry has changed since: the same food as it is now, or else what fits the name.
    mutating func lookAgain(in items: [PantryItem]) {
        guard action != .add, let id = target?.id else { return }
        if let now = items.first(where: { $0.id == id }) {
            candidates = candidates.map { old in items.first { $0.id == old.id } ?? old }
            target = now
        } else {
            let found = PantryMatch.find(name, productID: match?.id, in: items).filter { !$0.amount.isOut }
            candidates = found
            target = found.first
        }
    }

    /// Nobody can take 200 ml from "Have". What can be said is how much is left.
    private mutating func fitAmount() {
        guard action.takesOut, case .quantity = amount, let target, target.amount.isLevel else { return }
        action = .set
        amount = target.amount
    }

    /// The person says something else happened.
    mutating func setAction(_ new: PantryAction) {
        guard new != action else { return }
        if new.takesOut {
            if !action.takesOut { amount = .level(.out) }
        } else if case .level(.out) = amount {
            amount = new == .set ? target?.amount ?? .level(.low) : .level(.have)
        }
        action = new
    }

    var hasValidName: Bool {
        (1...Self.maxNameLength).contains(title.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count)
    }

    var hasValidAmount: Bool {
        switch action {
        case .add: return amount.canBeAdded
        case .set: return amount.canBeSet
        case .used, .thrownAway:
            guard case .quantity(let value, let unit) = amount else { return true }
            guard case .quantity(_, let other) = target?.amount else { return target == nil }
            return value > 0 && unit.convert(value, to: other) != nil
        }
    }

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

    /// Food that ran out shows once, and not at all once there is more of it.
    private static func withoutOldRows(_ items: [PantryItem]) -> [PantryItem] {
        func food(_ item: PantryItem) -> String { item.productID?.uuidString ?? PantryMatch.key(item.name) }
        var seen = Set(items.filter { !$0.amount.isOut }.map(food))
        return items.filter { !$0.amount.isOut || seen.insert(food($0)).inserted }
    }

    /// What to buy of the food that is tracked roughly: low or out, wherever it shows, and no more of it in
    /// another row.
    static func runningOut(_ items: [PantryItem]) -> [PantryItem] {
        func isSame(_ a: PantryItem, _ b: PantryItem) -> Bool {
            (a.productID != nil && a.productID == b.productID) || PantryMatch.key(a.name) == PantryMatch.key(b.name)
        }
        let there = items.filter { !$0.amount.isOut && $0.amount != .level(.low) }
        return items.filter { $0.amount == .level(.low) || $0.amount == .level(.out) }.reduce(into: []) { found, item in
            if !(there + found).contains(where: { isSame($0, item) }) { found.append(item) }
        }
    }

    static func sort(_ items: [PantryItem], today: Day) -> [(section: PantrySection, items: [PantryItem])] {
        let groups = Dictionary(grouping: withoutOldRows(items)) { of($0, today: today) }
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
