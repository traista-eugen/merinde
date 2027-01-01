import Foundation

/// What one piece holds: 400 g. `1 pc` is sold by the piece.
struct Pack: Codable, Hashable, Sendable {
    let amount: Double
    let unit: PantryUnit

    /// Nil when it is sold by the piece.
    var text: String? { self == .piece ? nil : Amount.exact(amount, unit.rawValue) }
    var spoken: String? { self == .piece ? nil : Amount.spokenExact(amount, unit.rawValue) }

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
        [name, Amount.exact(quantity, unit?.rawValue)].compactMap(\.self).joined(separator: " · ")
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
    /// Nil while what was typed can't be read. So are `paid` and `discount`: nobody guesses, and it can't be saved.
    var quantity: Double?
    var unit: PantryUnit
    /// Nil with pieces: nobody knows how much one holds.
    var pack: Pack?
    /// Sizes to choose from.
    private(set) var packs: [Pack]
    /// For the whole line, after `discount`.
    var paid: Int?
    /// 0 without one.
    var discount: Int?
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
    /// "It isn't that one"
    private(set) var rejectedTicks: Set<UUID> = []
    private(set) var isUncertain: Bool
    /// The person has looked at it.
    private(set) var isChecked = false
    /// The product isn't there any more: another one has to be chosen.
    private(set) var isProductGone = false
    /// The switch. What is linked goes along whatever it says.
    private var isForPantry: Bool

    static let maxNameLength = 80

    init(
        id: UUID = UUID(), kind: ReceiptLineKind = .item, rawText: String = "", product: ReceiptProduct? = nil, name: String, quantity: Double? = 1,
        unit: PantryUnit = .pc, pack: Pack? = nil, packs: [Pack] = [], paid: Int?, discount: Int? = 0, discountLabel: String? = nil,
        usesLoyaltyCard: Bool = false, isFood: Bool = true, allergens: [String] = [], hiddenAllergens: [String] = [], tickedID: UUID? = nil,
        isUncertain: Bool = false
    ) {
        (self.id, self.kind, self.rawText, self.product, self.name) = (id, kind, rawText, product, name)
        (self.quantity, self.unit, self.pack, self.packs) = (quantity, unit, pack, packs)
        (self.paid, self.discount, self.discountLabel, self.usesLoyaltyCard) = (paid, discount, discountLabel, usesLoyaltyCard)
        (isReadAsFood, self.allergens, self.hiddenAllergens) = (isFood, allergens, hiddenAllergens)
        (self.tickedID, self.isUncertain) = (tickedID, isUncertain)
        isForPantry = isFood
    }

    /// The backend adds nothing twice. It needs what is linked too, for the amount and for the allergens on the receipt.
    var goesToPantry: Bool {
        get { kind == .item && (isForPantry || tickedID != nil) }
        set { isForPantry = newValue }
    }
    /// What goes to the pantry is food, also when it was taken for something else.
    var isFood: Bool { kind == .item && (isReadAsFood || goesToPantry) }
    /// The person said that it isn't what was ticked, and nothing else that was ticked is it.
    var isNotTicked: Bool { tickedID == nil && !rejectedTicks.isEmpty }
    var regularPrice: Int? { paid.flatMap { paid in discount.map { paid + $0 } } }
    var hasAmounts: Bool {
        guard let quantity, let paid, let discount else { return false }
        return (0.001...100_000).contains(quantity) && (0...Money.most).contains(paid) && (0...Money.most).contains(discount)
    }

    /// Whether somebody has to look at it.
    var needsCheck: Bool { isProductGone || !isChecked && (isUncertain || !hiddenAllergens.isEmpty) }
    /// So that a price per kg or litre can be worked out. It can be saved without.
    var asksForPack: Bool { isFood && unit == .pc && pack == nil }

    /// "400 g", "2 × 400 g", "1,2 kg", "3"; nil for one piece.
    var amountText: String? { quantity.flatMap { Self.amount($0, unit, pack?.text, Amount.exact) } }
    var spokenAmount: String? { quantity.flatMap { Self.amount($0, unit, pack?.spoken, Amount.spokenExact) } }

    static func amount(_ quantity: Double, _ unit: PantryUnit, _ pack: String?, _ text: (Double?, String?) -> String?) -> String? {
        guard unit == .pc else { return text(quantity, unit.rawValue) }
        if quantity == 1 { return pack }
        return pack.map { "\(Amount.number(quantity)) × \($0)" } ?? text(quantity, unit.rawValue)
    }

    var hasValidName: Bool {
        product != nil || (1...Self.maxNameLength).contains(name.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count)
    }
    var isValid: Bool {
        !isProductGone && (kind != .item || hasValidName) && hasAmounts && (pack?.isValid ?? true)
    }

    // MARK: Correcting it

    /// The person says that it is this product.
    mutating func choose(_ found: FoundProduct) {
        product = ReceiptProduct(id: found.id, name: found.name)
        name = found.name
        // One that the receipt doesn't say itself was the other product's.
        if let pack, !pack.isPrinted(in: rawText), !found.packs.contains(pack) { self.pack = nil }
        packs = found.packs
        if !isLinkedByHand { tickedID = unlessRejected(found.tickedID) }
        chosen(has: found.allergens)
    }

    /// The person says that it is something new.
    mutating func choose(new name: String) {
        product = nil
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let pack, !pack.isPrinted(in: rawText) { self.pack = nil }
        packs = []
        if !isLinkedByHand { tickedID = nil }
        // The backend makes the new product with them.
        chosen(has: allergens)
    }

    private mutating func chosen(has allergens: [String]) {
        hiddenAllergens = self.allergens.filter { !allergens.contains($0) }
        isProductGone = false
        // An allergen that the new product hides has to be seen again.
        isChecked = hiddenAllergens.isEmpty
    }

    /// "This is that one", or nil: it isn't what was ticked.
    mutating func link(to ticked: UUID?) {
        if let ticked { rejectedTicks.remove(ticked) } else if let tickedID { rejectedTicks.insert(tickedID) }
        tickedID = ticked
        // Another product can still be something else that was ticked.
        isLinkedByHand = ticked != nil
    }

    private func unlessRejected(_ ticked: UUID?) -> UUID? { ticked.flatMap { rejectedTicks.contains($0) ? nil : $0 } }

    /// The receipt is of another day. What the person linked stays; the rest is what the products found for that day say.
    fileprivate mutating func findTick(in found: [FoundProduct]) {
        guard isFood, !isLinkedByHand else { return }
        let same = found.first { other in
            if other.tickedID == nil { return false }
            guard let product else { return other.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
            return other.id == product.id
        }
        // The backend may have linked it by another name. That one counts while it is still from around the day.
        let before = found.contains { $0.tickedID == tickedID } ? tickedID : nil
        tickedID = unlessRejected(same?.tickedID ?? before)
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
    var date: Day? { didSet { if date != oldValue { (isDateConfirmed, needsTicks) = (false, true) } } }
    var time: TimeOfDay?
    var currency: String?
    var total: Int?
    var lines: [ReceiptLine]
    var ticked: [TickedFood] = []
    /// The date was corrected, so what was ticked around it has to be asked again.
    private(set) var needsTicks = false

    var status = Status.checking
    /// Sent without an answer. The backend may have it, so it can't be changed or thrown away without asking there.
    var mayBeSaved = false
    var twin: Twin?
    /// "Save anyway"
    var savesAnyway = false
    /// The backend didn't take it as it is.
    var isRefused = false
    /// Somebody threw it away here, and nobody knows whether the backend heard.
    var isThrownAway = false
    /// An old date is the right one.
    private(set) var isDateConfirmed = false

    static let maxLines = 200

    /// What the total has more than the lines. Nil while one of the amounts isn't known.
    var difference: Int? {
        let paid = lines.compactMap { line in line.paid.map(line.kind.signed) }
        guard let total, paid.count == lines.count else { return nil }
        return total - paid.reduce(0, +)
    }
    /// All discounts together.
    var saved: Int { lines.reduce(0) { $0 + ($1.discount ?? 0) } }

    // MARK: Where a line shows

    var toCheck: [ReceiptLine] { lines.filter(\.needsCheck) }
    var fromList: [ReceiptLine] { lines.filter { !$0.needsCheck && $0.tickedID != nil } }
    var matched: [ReceiptLine] { lines.filter { !$0.needsCheck && $0.tickedID == nil } }
    /// Ticked around that day, and no line stands for it.
    var unmatchedTicks: [TickedFood] {
        let found = Set(lines.compactMap(\.tickedID))
        return ticked.filter { !found.contains($0.id) }
    }

    /// What to search for after the date was corrected: the food on the receipt, and what was offered for the old date.
    var namesToFind: [String] {
        let names = lines.filter { $0.isFood && !$0.isProductGone }.map(\.name) + ticked.map(\.name)
        var seen: Set<String> = []
        return names.filter { (2...ReceiptLine.maxNameLength).contains($0.count) && seen.insert($0.lowercased()).inserted }
    }

    /// Takes what was ticked around the corrected date from the products found for it.
    mutating func setTicks(from found: [FoundProduct]) {
        for index in lines.indices { lines[index].findTick(in: found) }
        let linked = Set(lines.compactMap(\.tickedID)), known = Set(found.compactMap(\.tickedID))
        var all = ticked.filter { known.contains($0.id) || linked.contains($0.id) }
        for product in found {
            guard let id = product.tickedID, !all.contains(where: { $0.id == id }) else { continue }
            all.append(TickedFood(id: id, name: product.name, quantity: nil, unit: nil, level: nil))
        }
        (ticked, needsTicks) = (all, false)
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

    /// It waits, and never went out.
    var canBeTakenBack: Bool { status == .waiting && !mayBeSaved }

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
    /// Nil when this version of the app doesn't know it.
    let unit: PantryUnit?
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
