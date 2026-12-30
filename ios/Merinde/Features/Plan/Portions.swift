import Foundation

/// How big someone's portion is ([rules](../../../../docs/portions.md#set-by-hand)).
enum Portions {
    static let range = 0.5...2.0
    static let step = 0.25

    /// What to cook for these: together, up to a whole serving. As the server works it out.
    static func servings(_ sizes: [Double]) -> Int { min(max(Int(sizes.reduce(0, +).rounded(.up)), 1), 20) }
}

/// How a cooked dish is shared out: everyone takes their part, and the rest is left. When it is too little, everyone gets
/// less in the same proportion.
struct DishShares: Equatable, Sendable {
    let parts: [EaterPart]
    /// How many servings there are.
    let servings: Int
    let amount: CookedDish.Amount?

    /// `cooked` is another number to cook than planned, picked on the recipe. A dish that is cooked is what it is.
    init(_ dish: PlannedMeal, cooking picked: Int? = nil) {
        parts = dish.parts
        let planned = dish.cooked.servings ?? dish.planned ?? Portions.servings(dish.parts.map(\.size))
        servings = dish.isCooked ? planned : picked ?? planned
        amount = dish.cooked.amount
    }

    private var together: Double { parts.map(\.size).reduce(0, +) }
    var isTooLittle: Bool { Double(servings) < together }
    /// Would be enough for everyone.
    var enough: Int { Int(together.rounded(.up)) }
    var left: Double { max(Double(servings) - together, 0) }

    /// Servings of the recipe on the plate of someone with this part.
    func served(_ size: Double) -> Double { isTooLittle ? size * Double(servings) / together : size }

    /// In grams or millilitres, once someone said how much came out.
    func weight(_ size: Double) -> Double? { amount.map { Double($0.value) * served(size) / Double(servings) } }
    var leftWeight: Double? { left > 0 ? amount.map { Double($0.value) * left / Double(servings) } : nil }
}

enum PortionText {
    /// "1¼ servings"
    static func servings(_ size: Double) -> String {
        // The catalogue's plurals need a whole number in the text, so it is taken off again. ½ and 1 take the singular.
        let counted = String(localized: "\(size <= 1 ? 1 : max(2, Int(size.rounded()))) servings")
        return Amount.number(size) + counted.drop(while: \.isNumber)
    }

    /// "Large portion, 1½". Nil for a normal one.
    static func named(_ portion: Double?) -> String? {
        guard let portion, portion != 1 else { return nil }
        return portion < 1 ? String(localized: "Small portion, \(Amount.number(portion))") : String(localized: "Large portion, \(Amount.number(portion))")
    }

    /// "Ana 1½ · Mihai 1"
    static func parts(_ shares: DishShares, in household: HouseholdInfo?) -> String {
        shares.parts.map { "\(household.name(of: $0.person))\u{a0}\(Amount.number($0.size))" }.joined(separator: " · ")
    }

    /// "4 servings would be enough for everyone. With 3, each gets a bit less.", or "¾ serving left". Nil when it is just right.
    static func rest(_ shares: DishShares) -> String? {
        if shares.isTooLittle {
            return String(localized: "\(servings(Double(shares.enough))) would be enough for everyone. With \(shares.servings), each gets a bit less.")
        }
        return shares.left > 0 ? String(localized: "\(servings(shares.left)) left") : nil
    }

    /// "about 600 g", to the nearest 10.
    static func weight(_ value: Double, _ unit: CookedDish.Unit) -> String {
        String(localized: "about \(NutritionText.number(value, to: 10))\u{a0}\(unit.rawValue)")
    }

    static func spokenWeight(_ value: Double, _ unit: CookedDish.Unit) -> String {
        let spoken = Amount.spoken((value / 10).rounded() * 10, unit.rawValue) ?? ""
        return String(localized: "about \(spoken)")
    }

    /// "25%"
    static func percent(_ value: Int) -> String { (Double(value) / 100).formatted(.percent.precision(.fractionLength(0))) }

    /// "~600 kcal" of this many servings. The nutrition of a recipe is per serving.
    static func calories(_ kcal: Double) -> String { NutritionText.calories(kcal, isEstimated: true) }
}

extension HouseholdInfo? {
    /// "You", their name, or "Member" for someone this phone doesn't know yet.
    func name(of person: UUID) -> String {
        guard let home = self, let member = home.members.first(where: { $0.userID == person }) else { return String(localized: "Member") }
        return home.shownName(of: member)
    }
}

extension HouseholdInfo {
    /// Everyone's portions together, up to a whole serving: what to start from. Nil people is everyone.
    func servings(for people: Set<UUID>?) -> Int {
        let known = members.filter { people?.contains($0.userID) ?? true }
        // Those this phone doesn't know yet count as one.
        let others = people.map { $0.subtracting(memberIDs).count } ?? 0
        return Portions.servings(known.map { $0.portion ?? 1 } + Array(repeating: 1, count: others))
    }
}
