import Foundation

/// What one piece holds: 400 g. `1 pc` is sold by the piece.
struct Pack: Codable, Hashable, Sendable {
    let amount: Double
    let unit: PantryUnit

    /// Nil when it is sold by the piece.
    var text: String? { self == .piece ? nil : Amount.text(amount, unit.rawValue) }
    var spoken: String? { self == .piece ? nil : Amount.spoken(amount, unit.rawValue) }

    static let piece = Pack(amount: 1, unit: .pc)

    /// The backend keeps three decimals.
    var isValid: Bool { (0.001...100_000).contains(amount) }

    /// Whether a receipt's text says this size itself: "400G", "1,5 L" for 1500 ml.
    func isPrinted(in text: String) -> Bool {
        text.matches(of: /([0-9]+(?:[.,][0-9]+)?)\s*(KG|GR|G|ML|L|BUC)\b/.ignoresCase()).contains { match in
            guard let value = Amount.parse(String(match.1)) else { return false }
            let printed: PantryUnit = switch match.2.lowercased() {
            case "kg": .kg
            case "g", "gr": .g
            case "ml": .ml
            case "l": .l
            default: .pc
            }
            return printed.convert(value, to: unit).map { abs($0 - amount) < 0.001 } ?? false
        }
    }
}

struct ReceiptProduct: Codable, Hashable, Sendable {
    let id: UUID
    let name: String
}

/// A product to correct a line with.
struct FoundProduct: Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    let allergens: [String]
    let packs: [Pack]
    /// What was ticked on the list around that day and seems to be this.
    let tickedID: UUID?
}

/// Food ticked on the list around the day of a receipt, that no receipt stands for yet.
struct TickedFood: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let quantity: Double?
    let unit: PantryUnit?
    let level: StockLevel?

    /// "Lapte · 2 l"
    var text: String {
        [name, Amount.text(quantity, unit?.rawValue)].compactMap(\.self).joined(separator: " · ")
    }
}

enum ReceiptLineKind: String, Codable, Sendable {
    case item, deposit
    /// Money given back: `paid` is positive all the same.
    case `return`

    /// What it adds to the total.
    func signed(_ paid: Int) -> Int { self == .return ? -paid : paid }
}

/// A line of a receipt that isn't saved yet.
struct ReceiptLine: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var kind: ReceiptLineKind
    /// As printed. It goes back unchanged: the backend recognises the line by it.
    let rawText: String
    /// Nil: saving makes a new one called `name`.
    private(set) var product: ReceiptProduct?
    private(set) var name: String
    var quantity: Double
    var unit: PantryUnit
    /// Nil with pieces: nobody knows how much one holds.
    var pack: Pack?
    /// Sizes to choose from.
    private(set) var packs: [Pack]
    /// For the whole line, after `discount`.
    var paid: Int
    var discount: Int
    var discountLabel: String?
    var usesLoyaltyCard: Bool
    /// Bags and the like aren't.
    private let isReadAsFood: Bool
    /// What the receipt names. **Never changes,** whatever product is chosen: the food keeps them.
    let allergens: [String]
    /// Those of them that the product doesn't have.
    private(set) var hiddenAllergens: [String]
    /// What was ticked on the list and is this, so it is in the pantry already.
    private(set) var tickedID: UUID?
    private(set) var isLinkedByHand = false
    private(set) var isUncertain: Bool
    /// The person has looked at it.
    private(set) var isChecked = false
    /// The product isn't there any more: another one has to be chosen.
    private(set) var isProductGone = false
    var goesToPantry: Bool

    static let maxNameLength = 80

    init(
        id: UUID = UUID(), kind: ReceiptLineKind = .item, rawText: String = "", product: ReceiptProduct? = nil, name: String, quantity: Double = 1,
        unit: PantryUnit = .pc, pack: Pack? = nil, packs: [Pack] = [], paid: Int, discount: Int = 0, discountLabel: String? = nil,
        usesLoyaltyCard: Bool = false, isFood: Bool = true, allergens: [String] = [], hiddenAllergens: [String] = [], tickedID: UUID? = nil,
        isUncertain: Bool = false
    ) {
        (self.id, self.kind, self.rawText, self.product, self.name) = (id, kind, rawText, product, name)
        (self.quantity, self.unit, self.pack, self.packs) = (quantity, unit, pack, packs)
        (self.paid, self.discount, self.discountLabel, self.usesLoyaltyCard) = (paid, discount, discountLabel, usesLoyaltyCard)
        (isReadAsFood, self.allergens, self.hiddenAllergens) = (isFood, allergens, hiddenAllergens)
        (self.tickedID, self.isUncertain) = (tickedID, isUncertain)
        goesToPantry = isFood && kind == .item
    }

    /// What goes to the pantry is food, also when it was taken for something else.
    var isFood: Bool { kind == .item && (isReadAsFood || goesToPantry) }
    var regularPrice: Int { paid + discount }

    /// Whether somebody has to look at it.
    var needsCheck: Bool { isProductGone || !isChecked && (isUncertain || !hiddenAllergens.isEmpty) }
    /// So that a price per kg or litre can be worked out. It can be saved without.
    var asksForPack: Bool { isFood && unit == .pc && pack == nil }

    /// "400 g", "2 × 400 g", "1,2 kg", "3"; nil for one piece.
    var amountText: String? { Self.amount(quantity, unit, pack?.text, Amount.text) }
    var spokenAmount: String? { Self.amount(quantity, unit, pack?.spoken, Amount.spoken) }

    static func amount(_ quantity: Double, _ unit: PantryUnit, _ pack: String?, _ text: (Double?, String?) -> String?) -> String? {
        guard unit == .pc else { return text(quantity, unit.rawValue) }
        if quantity == 1 { return pack }
        return pack.map { "\(Amount.number(quantity)) × \($0)" } ?? text(quantity, unit.rawValue)
    }

    var hasValidName: Bool {
        product != nil || (1...Self.maxNameLength).contains(name.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count)
    }
    var isValid: Bool {
        !isProductGone && (kind != .item || hasValidName) && (0.001...100_000).contains(quantity) && (0...Money.most).contains(paid)
            && (0...Money.most).contains(discount) && (pack?.isValid ?? true)
    }

    // MARK: Correcting it

    /// The person says that it is this product.
    mutating func choose(_ found: FoundProduct) {
        product = ReceiptProduct(id: found.id, name: found.name)
        name = found.name
        // One that the receipt doesn't say itself was the other product's.
        if let pack, !pack.isPrinted(in: rawText), !found.packs.contains(pack) { self.pack = nil }
        packs = found.packs
        if !isLinkedByHand { tickedID = found.tickedID }
        chosen(has: found.allergens)
    }

    /// The person says that it is something new.
    mutating func choose(new name: String) {
        product = nil
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let pack, !pack.isPrinted(in: rawText) { self.pack = nil }
        packs = []
        if !isLinkedByHand { tickedID = nil }
        chosen(has: [])
    }

    private mutating func chosen(has allergens: [String]) {
        hiddenAllergens = self.allergens.filter { !allergens.contains($0) }
        isProductGone = false
        // An allergen that the new product hides has to be seen again.
        isChecked = hiddenAllergens.isEmpty
    }

    /// "This is that one", or nil: it isn't what was ticked.
    mutating func link(to ticked: UUID?) {
        tickedID = ticked
        isLinkedByHand = true
        // The backend adds nothing twice, and needs it to fill in the amount.
        if ticked != nil { goesToPantry = true }
    }

    /// The person has looked, and it is right.
    mutating func confirm() { isChecked = true }

    mutating func loseProduct() { (isProductGone, isChecked) = (true, false) }
}

/// A receipt that was read, or typed, and isn't saved yet. It stays on the phone until the backend has it.
/// A new field needs a default when it is decoded, or an update of the app would lose what waits.
struct ReceiptDraft: Identifiable, Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable {
        /// The person is looking at it, or will.
        case checking
        /// The person has saved it, and it goes to the backend as soon as it can.
        case waiting
    }

    /// The saved receipt that this one looks like.
    struct Twin: Codable, Equatable, Sendable {
        let id: UUID?
        var info: ReceiptInfo?
    }

    /// The saved receipt's. Made once, so that a double tap or a lost answer saves it once.
    let id: UUID
    /// The reading's.
    let requestID: UUID
    var chain: String?
    var branch: String?
    /// "RO"
    var country: String?
    var date: Day? { didSet { if date != oldValue { isDateConfirmed = false } } }
    var time: TimeOfDay?
    var currency: String?
    var total: Int?
    var lines: [ReceiptLine]
    var ticked: [TickedFood] = []

    var status = Status.checking
    /// Sent without an answer. The backend may have it, so it can't be changed or thrown away without asking there.
    var mayBeSaved = false
    var twin: Twin?
    /// "Save anyway"
    var savesAnyway = false
    /// The backend didn't take it as it is.
    var isRefused = false
    /// An old date is the right one.
    private(set) var isDateConfirmed = false

    static let maxLines = 200

    /// What the total has more than the lines. Nil without a total.
    var difference: Int? { total.map { $0 - lines.reduce(0) { $0 + $1.kind.signed($1.paid) } } }
    /// All discounts together.
    var saved: Int { lines.reduce(0) { $0 + $1.discount } }

    // MARK: Where a line shows

    var toCheck: [ReceiptLine] { lines.filter(\.needsCheck) }
    var fromList: [ReceiptLine] { lines.filter { !$0.needsCheck && $0.tickedID != nil } }
    var matched: [ReceiptLine] { lines.filter { !$0.needsCheck && $0.tickedID == nil } }
    /// Ticked around that day, and no line stands for it.
    var unmatchedTicks: [TickedFood] {
        let found = Set(lines.compactMap(\.tickedID))
        return ticked.filter { !found.contains($0.id) }
    }

    // MARK: Before saving

    /// More than a year ago, or not here yet: the year may be misread.
    func hasOddDate(today: Day = Day()) -> Bool {
        guard let date, !isDateConfirmed else { return false }
        return date > today || (date.year + 1, date.month, date.day) < (today.year, today.month, today.day)
    }

    mutating func confirmDate() { isDateConfirmed = true }

    /// The backend knows the country only from RON.
    var needsCountry: Bool { country == nil && currency != "RON" }
    var hasHeader: Bool { date != nil && total != nil && currency != nil && !needsCountry }
    var canSave: Bool { hasHeader && lines.allSatisfy(\.isValid) && lines.count <= Self.maxLines && status == .checking }

    /// Lines whose allergens the product doesn't have, and that nobody has looked at.
    var unseenAllergens: [ReceiptLine] { lines.filter { $0.needsCheck && !$0.hiddenAllergens.isEmpty } }

    mutating func change(_ id: ReceiptLine.ID, _ change: (inout ReceiptLine) -> Void) {
        if let index = lines.firstIndex(where: { $0.id == id }) { change(&lines[index]) }
    }

    /// "Save anyway"
    mutating func isAnother() { (savesAnyway, twin) = (true, nil) }
}

/// A saved receipt, as the list shows it.
struct ReceiptInfo: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let chain: String?
    let branch: String?
    let date: Day
    let time: TimeOfDay?
    let currency: String
    let total: Int
    let saved: Int
    /// How many lines are items.
    let items: Int
    let createdBy: UUID?
    let createdAt: Date
}

struct SavedReceiptLine: Equatable, Sendable {
    enum Stock: String, Sendable {
        case added
        /// It was there already, ticked on the list.
        case fromList = "from_list"
    }

    let kind: ReceiptLineKind
    let rawText: String
    let name: String
    let productID: UUID?
    let quantity: Double
    let unit: PantryUnit
    let pack: Pack?
    let paid: Int
    let discount: Int
    let discountLabel: String?
    let usesLoyaltyCard: Bool
    let isFood: Bool
    /// Per `priceUnit`; nil when the pack isn't known.
    let unitPrice: Int?
    let priceUnit: PantryUnit?
    let stock: Stock?
}

/// A saved receipt. It can't be edited, only deleted.
struct Receipt: Equatable, Sendable {
    let info: ReceiptInfo
    let difference: Int
    let lines: [SavedReceiptLine]
}
