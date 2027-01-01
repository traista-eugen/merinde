import Foundation

enum SpendingPeriod: String, CaseIterable, Sendable {
    case week, month
}

/// What the household spent in one currency. Two currencies are never added up.
struct Spending: Identifiable, Equatable, Sendable {
    struct Shop: Equatable, Sendable {
        /// Nil: the receipts named none.
        let chain: String?
        let total: Int
    }

    struct Period: Equatable, Sendable {
        let from: Day
        let to: Day
        let total: Int
        let receipts: Int
        /// The most first.
        let shops: [Shop]
    }

    let currency: String
    /// The period before this one, until the same day.
    let previousSoFar: Int
    /// The oldest first, the last one is now.
    let periods: [Period]

    var id: String { currency }
    var now: Period? { periods.last }

    /// By how many percent it is more (or less) than the period before by now. Nil when there is nothing to compare with.
    var change: Int? {
        guard let now, previousSoFar > 0 else { return nil }
        return Int((Double(now.total - previousSoFar) / Double(previousSoFar) * 100).rounded())
    }
}

/// What a product costs now, where the household last bought it. Prices are before discounts.
struct PriceChange: Equatable, Sendable {
    let chain: String
    let boughtOn: Day
    let unit: PantryUnit
    /// Per `unit`.
    let was: Int
    let now: Int
    /// Below 0: cheaper.
    let percent: Int
    /// The Monday of the week.
    let seenIn: Day
}

struct ProductPriceChange: Identifiable, Equatable, Sendable {
    let product: ReceiptProduct
    let change: PriceChange

    var id: String { "\(product.id) \(change.chain)" }
}

struct PriceChanges: Equatable, Sendable {
    let currency: String
    /// What rose most first, what fell most last.
    let changes: [ProductPriceChange]
}

/// What a product costs at each shop, per kg, litre or piece.
struct ProductPrices: Equatable, Sendable {
    struct Point: Equatable, Sendable {
        /// The Monday of the week.
        let week: Day
        let price: Int
    }

    struct Latest: Equatable, Sendable {
        let week: Day
        let unitPrice: Int
        /// For one piece, or a kilo or litre of what is weighed.
        let paid: Int
        /// Before a discount.
        let regular: Int?
        let usesLoyaltyCard: Bool
        let pack: Pack?
    }

    struct Shop: Identifiable, Equatable, Sendable {
        let chain: String
        /// Per unit, today. Nil: it was last seen long ago.
        let now: Int?
        let latest: Latest
        /// The last three months, the oldest first.
        let points: [Point]

        var id: String { chain }
    }

    let product: ReceiptProduct
    let currency: String
    /// Nil without prices, as are the next two.
    let unit: PantryUnit?
    let cheapest: String?
    let sinceLast: PriceChange?
    /// The cheapest first.
    let shops: [Shop]

    var cheapestShop: Shop? { shops.first { $0.chain == cheapest && $0.now != nil } }

    /// More lines than this can't be told apart. The others are in the list below the chart.
    static let mostLines = 4
    /// Always in the same order, so a shop keeps its colour when another one becomes the cheapest.
    var lines: [Shop] {
        shops.filter { !$0.points.isEmpty }.prefix(Self.mostLines).sorted { $0.chain.localizedStandardCompare($1.chain) == .orderedAscending }
    }
}

/// What the shopping list costs at each shop.
struct ListPrices: Equatable, Sendable {
    struct Shop: Identifiable, Equatable, Sendable {
        let chain: String
        /// About: what it has no price for counts as at the other shops.
        let total: Int
        let priced: Int

        var id: String { chain }
    }

    struct Part: Identifiable, Equatable, Sendable {
        let chain: String
        let total: Int
        let items: [ListItem.ID]

        var id: String { chain }
    }

    struct Split: Equatable, Sendable {
        let saves: Int
        let total: Int
        let parts: [Part]
        /// Neither shop's sum has these: the cheapest shop has no price for them.
        let leftOut: [ListItem.ID]

        /// The same things at the cheapest shop alone. Not that shop's own total, which also counts what is left out.
        var insteadOf: Int { total + saves }
    }

    let currency: String
    let items: Int
    /// Nil: too little is known to say.
    let cheapest: String?
    /// The cheapest first.
    let shops: [Shop]
    /// Nil when it isn't worth it.
    let split: Split?

    var cheapestShop: Shop? { shops.first { $0.chain == cheapest } }
}
