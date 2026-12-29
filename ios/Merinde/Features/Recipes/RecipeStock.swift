import Foundation

/// What the pantry says about one ingredient.
struct IngredientStock: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case have
        /// Tracked roughly, and little is left.
        case low
        case notEnough
        case missing
        /// Nothing to say: water, or "to taste" of something the pantry doesn't list.
        case untracked
    }

    /// How much of one pantry item cooking uses.
    struct Use: Equatable, Sendable {
        let item: PantryItem.ID
        let amount: PantryAmount
        /// What is there after it.
        let left: PantryAmount

        /// Both in small units when the large ones would round a spoon away: "−3 g → 997 g", not "−0 kg → 1 kg".
        var shown: (amount: PantryAmount, left: PantryAmount) {
            guard case .quantity(let value, let unit) = amount, case .quantity(let rest, _) = left, value < 0.1,
                let small = [PantryUnit.kg: PantryUnit.g, .l: .ml][unit]
            else { return (amount, left) }
            return (.quantity((value * 1000).rounded(), small), .quantity((rest * 1000).rounded(), small))
        }
    }

    var state: State
    /// What is there, when it isn't enough or can't be compared with the recipe's amount.
    var available: PantryAmount?
    /// Tracked as have, low or out, so cooking doesn't subtract from it.
    var isRough = false
    /// How much more it takes, for the shopping list; nil for "some".
    var lacking: PantryAmount?
    /// The same in the recipe's unit and not rounded, to add up over a plan.
    var lackingQuantity: Double?
    var lackingUnit: String?
    /// The first to go bad of what would be used, and its date.
    var item: PantryItem.ID?
    var expiresOn: Day?
    var isEstimated = false
    /// Only enough with food that is past its date.
    var countsExpired = false
    var uses: [Use] = []

    var isShort: Bool { state == .missing || state == .notEnough }
}

/// The pantry against a recipe: what is there, what is short, and what cooking would use.
struct RecipeStock: Equatable, Sendable {
    /// One per ingredient, in the recipe's order.
    let ingredients: [IngredientStock]

    var missing: Int { ingredients.filter { $0.state == .missing }.count }
    var notEnough: Int { ingredients.filter { $0.state == .notEnough }.count }

    /// Two ingredients can need the same food, so each counts on what the ones before it leave.
    /// `leavingOut` are positions of ingredients that don't come from the pantry; those use nothing.
    init(_ ingredients: [Ingredient], in pantry: PantryIndex, leavingOut: Set<Int> = []) {
        var left: [PantryItem.ID: PantryAmount] = [:]
        self.init(ingredients, in: pantry, leavingOut: leavingOut, left: &left)
    }

    /// `left` is what recipes cooked before this one leave, and then what this one leaves.
    init(_ ingredients: [Ingredient], in pantry: PantryIndex, leavingOut: Set<Int> = [], left: inout [PantryItem.ID: PantryAmount]) {
        self.ingredients = ingredients.enumerated().map { index, ingredient in
            var stock = Self.look(up: ingredient, in: pantry) { [left] in left[$0.id] ?? $0.amount }
            if leavingOut.contains(index) { stock.uses = [] }
            for use in stock.uses { left[use.item] = use.left }
            return stock
        }
    }

    private static let water: Set<[String]> = Set(["water", "apă", "apă caldă", "apă rece", "warm water", "cold water"].map(FoodName.words))
    /// Close enough: nobody shops for the last 2%.
    private static let tolerance = 0.02

    static func isWater(_ name: String) -> Bool { water.contains(FoodName.words(name)) }

    private static func look(
        up ingredient: Ingredient, in pantry: PantryIndex, amount: (PantryItem) -> PantryAmount
    ) -> IngredientStock {
        if isWater(ingredient.name) { return IngredientStock(state: .untracked) }
        let found = pantry.items(for: ingredient)
        let there = found.filter { !amount($0).isOut }
        guard let first = there.first else {
            if ingredient.quantity == nil, found.isEmpty { return IngredientStock(state: .untracked) }
            return IngredientStock(
                state: .missing, lacking: ingredient.quantity.flatMap { shoppingAmount($0, ingredient.unit) },
                lackingQuantity: ingredient.quantity, lackingUnit: ingredient.unit)
        }
        var stock = IngredientStock(state: .have, item: first.id, expiresOn: first.expiresOn, isEstimated: first.isEstimated)
        // Expired food comes last.
        stock.countsExpired = pantry.isExpired(first)
        let rough = there.filter { amount($0).isLevel }
        stock.isRough = rough.count == there.count

        guard let quantity = ingredient.quantity, quantity > 0, !stock.isRough else {
            if stock.isRough, rough.allSatisfy({ amount($0) == .level(.low) }) { stock.state = .low }
            return stock
        }

        /// The share of the ingredient that is still to be found.
        var open = 1.0
        var comparable: (total: Double, unit: PantryUnit)?
        for item in there {
            guard case .quantity(let value, let unit) = amount(item),
                let needed = KitchenMeasure.convert(quantity, ingredient.unit, of: ingredient.name, to: unit), needed > 0
            else { continue }
            if let sum = comparable {
                comparable?.total += unit.convert(value, to: sum.unit) ?? 0
            } else {
                comparable = (value, unit)
            }
            guard open > 0 else { continue }
            if pantry.isExpired(item) { stock.countsExpired = true }
            // Whether it is enough is decided before rounding: a spoon of sugar is next to nothing in kg.
            let wanted = needed * open, isEnough = value >= wanted
            let taken = isEnough ? min(value, rounded(wanted)) : value
            open = isEnough ? 0 : open - taken / needed
            guard taken > 0 else { continue }
            stock.uses.append(.init(item: item.id, amount: .quantity(taken, unit), left: .quantity(rounded(value - taken), unit)))
        }
        guard let comparable else {
            // "1 can" of something there are 400 g of: it is there, and nobody knows if it is enough.
            stock.available = amount(first)
            return stock
        }
        if open > tolerance, rough.isEmpty {
            stock.state = .notEnough
            stock.available = .quantity(rounded(comparable.total), comparable.unit)
            stock.lacking = shoppingAmount(quantity * open, ingredient.unit)
            (stock.lackingQuantity, stock.lackingUnit) = (quantity * open, ingredient.unit)
        }
        return stock
    }

    /// The backend keeps three decimals.
    private static func rounded(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }

    /// In a unit shops use. Spoons and cloves become "some": nobody buys 2 tablespoons of oil.
    static func shoppingAmount(_ quantity: Double, _ unit: String?) -> PantryAmount? {
        // Not a whole gram more because 0.1 + 0.2 is a bit more than 0.3.
        func up(_ value: Double) -> Double { (value - 0.000_001).rounded(.up) }
        return switch unit {
        case nil, "pc", "bunch": .quantity(max(1, up(quantity)), .pc)
        case "g", "ml": .quantity(max(1, up(quantity)), PantryUnit(rawValue: unit!)!)
        case "kg", "l": .quantity(max(0.01, up(quantity * 100) / 100), PantryUnit(rawValue: unit!)!)
        default: nil
        }
    }
}

/// The pantry by food, so that a whole list of recipes can look things up.
struct PantryIndex: Sendable {
    private var byProduct: [UUID: [PantryItem]] = [:]
    private var byName: [[String]: [PantryItem]] = [:]
    private let today: Day
    /// Staples such as "Sunflower oil", which a recipe calls "oil".
    private var staples: [(words: Set<String>, item: PantryItem)] = []

    init(_ items: [PantryItem], today: Day = Day()) {
        self.today = today
        let never = Day("9999-12-31")!
        func order(_ item: PantryItem) -> (Int, Day, String) {
            let day = item.expiresOn ?? never
            return (day < today ? 1 : 0, day, item.name)
        }
        // Soonest to go bad first, so that is used first. What has expired already comes last.
        for item in items.sorted(by: { order($0) < order($1) }) {
            let words = FoodName.words(item.name)
            if let product = item.productID { byProduct[product, default: []].append(item) }
            byName[words, default: []].append(item)
            if item.amount.isLevel { staples.append((Set(words), item)) }
        }
    }

    func isExpired(_ item: PantryItem) -> Bool { item.expiresOn.map { $0 < today } ?? false }

    private static let looseFoods = Set(
        ["oil", "ulei", "salt", "sare", "flour", "făină", "sugar", "zahăr", "vinegar", "oțet"].map(FoodName.words))
    /// Words that make another food of them: vanilla sugar, almond flour.
    private static let otherFoods = Set([
        "vanilla", "vanilie", "vanilat", "almond", "migdale", "coconut", "cocos", "corn", "porumb", "rice", "orez", "sesame", "susan",
        "chickpea", "năut", "truffle", "trufe", "chili", "garlic", "usturoi", "icing", "powdered", "pudră",
    ].flatMap(FoodName.words))

    /// The same product or name. A looser match only counts for a few staples that are tracked roughly, because
    /// nothing is ever subtracted from those: "milk" isn't the coconut milk, also when that has no amount.
    func items(for ingredient: Ingredient) -> [PantryItem] {
        let words = FoodName.words(ingredient.name)
        let named = byName[words] ?? []
        let product = ingredient.productID.flatMap { byProduct[$0] } ?? []
        let same = product + named.filter { item in !product.contains { $0.id == item.id } }
        guard same.isEmpty, Self.looseFoods.contains(words) else { return same }
        return staples.filter { Set(words).isSubset(of: $0.words) && $0.words.isDisjoint(with: Self.otherFoods) }.map(\.item)
    }
}
