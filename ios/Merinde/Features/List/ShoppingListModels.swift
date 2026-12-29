import Foundation

/// A row of the household's shopping list.
struct ListItem: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    let productID: UUID?
    let name: String
    /// Nil means "some".
    var quantity: Double?
    var unit: PantryUnit?
    /// The backend's kind of food, such as "dairy_fresh".
    var category: String? = nil
    /// Nil when nobody said whether it is.
    var saidToBeFood: Bool? = nil
    var isTicked = false
    var tickedBy: UUID? = nil
    var tickedAt: Date? = nil
    var addedBy: UUID? = nil

    var aisle: Aisle { Aisle(category: category) }
    /// What isn't food is ticked too, but doesn't go to the pantry.
    var isFood: Bool { saidToBeFood ?? (category != "non_food") }
    var amountText: String? { Amount.text(quantity, unit?.rawValue) }

    /// As it shows until the backend has the tick.
    mutating func apply(_ tick: ListTick) {
        guard tick.isTicked != isTicked else { return }
        isTicked = tick.isTicked
        tickedBy = tick.isTicked ? tick.by : nil
        tickedAt = tick.isTicked ? tick.at : nil
    }
}

/// Someone ticked or unticked an item. Of several per item only the last counts.
struct ListTick: Equatable, Codable, Sendable {
    let item: ListItem.ID
    let isTicked: Bool
    /// By this phone's clock. The backend only uses how long ago that was when it arrives.
    let at: Date
    let by: UUID
}

/// The list as this phone keeps it, to open and tick without internet.
struct SavedList: Codable, Equatable {
    let household: UUID
    let user: UUID
    var items: [ListItem]
    /// Not sent yet.
    var ticks: [ListTick]
}

/// The parts of a shop, in the order one walks through it.
enum Aisle: CaseIterable, Hashable, Sendable {
    case produce, dairy, bakery, meat, staples, other

    init(category: String?) {
        self = switch category {
        case "vegetables_fresh", "vegetables_root", "fruit_fresh": .produce
        case "dairy_fresh", "butter", "cheese_soft", "cheese_hard", "eggs": .dairy
        case "bread": .bakery
        case "meat_fresh", "fish_fresh": .meat
        case "dry_goods", "canned", "oils_condiments", "spices", "snacks", "coffee_tea", "drinks": .staples
        default: .other
        }
    }

    var title: String {
        switch self {
        case .produce: String(localized: "Produce")
        case .dairy: String(localized: "Dairy")
        case .bakery: String(localized: "Bakery")
        case .meat: String(localized: "Meat & fish")
        case .staples: String(localized: "Pantry staples")
        case .other: String(localized: "Other")
        }
    }
}

/// Something typed or dictated into the list, while it is read and saved. It stays after a failure.
struct ListEntry: Identifiable, Equatable {
    enum Status: Equatable {
        case adding
        case failed(AIFailure)
    }

    let id = UUID()
    let text: String
    /// The same for "Try again", so it is read only once.
    var call = AICall()
    var status = Status.adding

    /// Each line or part between commas as it is, for when it can't be read. "1,5 kg" is one amount.
    var asWritten: [NeededFood] {
        text.replacing(/([0-9]),([0-9])/) { "\($0.1)\u{0}\($0.2)" }
            .split(whereSeparator: { ",;".contains($0) || $0.isNewline })
            .map { $0.replacing("\u{0}", with: ",") }
            .map { String($0.trimmingCharacters(in: .whitespaces).prefix(DraftItem.maxNameLength)) }
            .filter { !$0.isEmpty }
            .map { NeededFood(name: $0) }
    }
}

/// A food to put on the list. Without a quantity it means "some".
struct NeededFood: Equatable, Sendable {
    var name: String
    var productID: UUID?
    var quantity: Double?
    var unit: PantryUnit?
    /// Nil when nobody said. What isn't food never goes to the pantry.
    var isFood: Bool?
}

extension NeededFood {
    /// What the pantry's parser read. "Out of milk" and "only 2 eggs left" mean to buy some.
    init(_ draft: DraftItem) {
        // A name that is only close stays as it was written.
        self.init(name: draft.name, productID: draft.match.flatMap { $0.score == 1 ? $0.id : nil }, isFood: draft.isFood)
        if draft.action == .add, case .quantity(let value, let unit) = draft.amount, value > 0 { (quantity, self.unit) = (value, unit) }
    }
}

/// What adding did to one row of the list, to take back.
struct ListAddition: Equatable, Sendable {
    let id: ListItem.ID
    /// False when the food was there already and only its amount went up.
    let isNew: Bool
    /// What it was set to.
    var quantity: Double? = nil
    let previousQuantity: Double?
}
