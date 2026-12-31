import Foundation

/// How big someone's portion is ([rules](../../../../docs/portions.md#set-by-hand)).
enum Portions {
    static let range = 0.5...2.0
    static let step = 0.25

    /// What to cook for these: together, up to a whole serving. As the server works it out.
    static func servings(_ sizes: [Double]) -> Int { min(max(Int(sizes.reduce(0, +).rounded(.up)), 1), 20) }
}

/// How a dish is shared out: everyone takes their part, and the rest is left. When it is too little, everyone gets
/// less in the same proportion.
struct DishShares: Equatable, Sendable {
    let parts: [EaterPart]
    /// How many servings there are.
    let servings: Int
    /// About how many grams of ingredients a serving has. Nil when nobody can tell.
    let grams: Double?

    /// `cooked` is another number to cook than planned, picked on the recipe. A dish that is cooked is what it is.
    init(_ dish: PlannedMeal, cooking picked: Int? = nil, of content: RecipeContent? = nil, title: String = "") {
        parts = dish.parts
        let planned = dish.cookedServings ?? dish.planned ?? Portions.servings(dish.parts.map(\.size))
        servings = dish.isCooked ? planned : picked ?? planned
        grams = content?.gramsPerServing(title: title)
    }

    private var together: Double { parts.map(\.size).reduce(0, +) }
    var isTooLittle: Bool { Double(servings) < together }
    /// Would be enough for everyone.
    var enough: Int { Int(together.rounded(.up)) }
    var left: Double { max(Double(servings) - together, 0) }

    /// Servings of the recipe on the plate of someone with this part.
    func served(_ size: Double) -> Double { isTooLittle ? size * Double(servings) / together : size }

    /// Of the ingredients on that plate.
    func weight(_ size: Double) -> Double? { shown(served(size)) }
    var leftWeight: Double? { shown(left) }

    /// Nil for next to nothing: "about 0 g" says nothing.
    private func shown(_ servings: Double) -> Double? { grams.map { $0 * servings }.flatMap { $0 >= 10 ? $0 : nil } }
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

    /// "about 600 g". It is only from the ingredients, so to the nearest 50.
    static func weight(_ grams: Double) -> String {
        String(localized: "about \(NutritionText.number(grams, to: step(grams)))\u{a0}\("g")")
    }

    static func spokenWeight(_ grams: Double) -> String {
        let step = step(grams), spoken = Amount.spoken((grams / step).rounded() * step, "g") ?? ""
        return String(localized: "about \(spoken)")
    }

    /// "about 600 g of raw ingredients", where nothing else says so: rice weighs more on the plate.
    static func rawWeight(_ grams: Double) -> String { String(localized: "\(weight(grams)) of raw ingredients") }
    static func spokenRawWeight(_ grams: Double) -> String { String(localized: "\(spokenWeight(grams)) of raw ingredients") }

    private static func step(_ grams: Double) -> Double { grams < 100 ? 10 : 50 }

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
