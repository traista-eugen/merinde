import Foundation

/// What happened to food in the pantry, as the backend's `change_pantry` names it.
enum PantryAction: String, Codable, CaseIterable, Sendable {
    /// It came in, or was at home already.
    case add
    /// Eaten, cooked or finished.
    case used
    /// Wasted; counts in the waste stats.
    case thrownAway = "thrown_away"
    /// This is how much is left.
    case set

    /// Used and thrown away take something out; without an amount, all of it.
    var takesOut: Bool { self == .used || self == .thrownAway }
}

/// One change to save. Changes are saved together and taken back together.
enum PantryChange: Equatable, Sendable {
    case add(DraftItem)
    /// All of it, or a quantity of it.
    case take(PantryItem.ID, PantryAction, PantryAmount?)
    case set(PantryItem.ID, PantryAmount)
    /// A recipe used this much. Skipped for food that can't be subtracted from any more.
    case cook(PantryItem.ID, PantryAmount)

    var isAdd: Bool { if case .add = self { true } else { false } }
}

/// One line of an item's history.
struct PantryEvent: Identifiable, Equatable, Sendable {
    enum Reason: String, Decodable, Sendable {
        case bought, cooked, used, corrected
        case thrownAway = "thrown_away"
    }

    let id: UUID
    let reason: Reason
    /// Signed while the unit stayed the same, otherwise the new amount.
    let change: Double?
    let unit: PantryUnit?
    let level: StockLevel?
    let unitBefore: PantryUnit?
    let userID: UUID?
    let date: Date
    /// Bought by ticking it on the shopping list.
    var isFromList = false

    var title: String { isFromList ? String(localized: "Ticked on the list") : reason.title }

    /// "−200 g", "+6", "500 ml", "Low".
    var amount: String? {
        if let level { return level.title }
        guard let change, let unit else { return nil }
        let isDifference = reason == .bought || unitBefore == unit
        let text = PantryAmount.quantity(isDifference ? abs(change) : change, unit).text
        return isDifference ? (change < 0 ? "−\(text)" : "+\(text)") : text
    }
}

extension PantryUnit {
    /// Nil when the units measure different things.
    func convert(_ value: Double, to other: PantryUnit) -> Double? {
        switch (self, other) {
        case _ where self == other: value
        case (.kg, .g), (.l, .ml): value * 1000
        case (.g, .kg), (.ml, .l): value / 1000
        default: nil
        }
    }
}

/// Finds the food in the pantry that a name means.
enum PantryMatch {
    /// Lower case, without diacritics, punctuation or double spaces, like the backend's `normalise_name`.
    static func key(_ name: String) -> String {
        name.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en"))
            .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    /// The same product or name; failing that, names that contain all words of the other ("iaurt" and
    /// "iaurt grecesc"), for the person to pick from. Soonest to go bad first.
    static func find(_ name: String, productID: UUID?, in items: [PantryItem]) -> [PantryItem] {
        let key = key(name)
        let same = items.filter { ($0.productID != nil && $0.productID == productID) || Self.key($0.name) == key }
        let words = Set(key.split(separator: " "))
        let found = !same.isEmpty || words.isEmpty ? same : items.filter {
            let other = Set(Self.key($0.name).split(separator: " "))
            return !other.isEmpty && (words.isSubset(of: other) || other.isSubset(of: words))
        }
        let never = Day("9999-12-31")!
        return found.sorted { ($0.expiresOn ?? never) < ($1.expiresOn ?? never) }
    }
}
