import Foundation

/// Turns a recipe's amounts into the pantry's units: g/kg and ml/l, spoons and cups, and a few rules per
/// food, such as 1 clove of garlic ≈ 5 g ([Ingredient matching](../../../../docs/architecture.md#ingredient-matching)).
enum KitchenMeasure {
    /// Grams of one piece, bunch, slice, clove or millilitre of a food.
    private struct Rule {
        /// Any of these; all the words of one have to be in the food's name.
        let names: [String]
        var piece: Double?
        var clove: Double?
        var slice: Double?
        var ml: Double?
    }

    /// The first that fits counts.
    private static let rules: [(names: [[String]], rule: Rule)] = [
        Rule(names: ["garlic", "usturoi"], piece: 50, clove: 5),
        Rule(names: ["spring onion", "green onion", "ceapă verde"], piece: 15),
        Rule(names: ["onion", "ceapă", "cepe"], piece: 110),
        Rule(names: ["potato", "potatoes", "cartof"], piece: 150),
        Rule(names: ["tomato", "tomatoes", "roșie"], piece: 120),
        Rule(names: ["carrot", "morcov"], piece: 80),
        Rule(
            names: [
                "bell pepper", "red pepper", "green pepper", "yellow pepper", "orange pepper", "sweet pepper", "ardei", "ardei gras", "ardei grași",
                "ardei capia", "ardei kapia",
            ], piece: 150),
        Rule(names: ["cucumber", "castravete"], piece: 300),
        Rule(names: ["courgette", "zucchini", "dovlecel"], piece: 250),
        Rule(names: ["aubergine", "eggplant", "vânătă", "vinete"], piece: 300),
        Rule(names: ["lime", "limetă", "lămâie verde"], piece: 70),
        Rule(names: ["lemon", "lămâie"], piece: 100),
        Rule(names: ["orange", "portocală"], piece: 200),
        Rule(names: ["apple", "măr", "mere"], piece: 180),
        Rule(names: ["banana", "banană"], piece: 120),
        Rule(names: ["egg", "ou"], piece: 55),
        Rule(names: ["bread", "pâine"], piece: 500, slice: 30),
        Rule(names: ["cheese", "ham", "cașcaval", "brânză", "șuncă"], slice: 20),
        Rule(names: ["breadcrumbs", "pesmet"], ml: 0.45),
        Rule(names: ["flour", "făină"], ml: 0.53),
        Rule(names: ["sugar", "zahăr", "rice", "orez"], ml: 0.85),
        Rule(names: ["cocoa", "cacao", "oats", "fulgi de ovăz"], ml: 0.4),
        Rule(names: ["salt", "sare"], ml: 1.2),
        Rule(names: ["honey", "miere"], ml: 1.4),
        Rule(names: ["oil", "ulei", "butter", "unt"], ml: 0.92),
        Rule(names: ["milk", "lapte", "yogurt", "iaurt", "cream", "smântână", "water", "apă"], ml: 1),
    ].map { rule in (rule.names.map(FoodName.words), rule) }

    /// Words that don't change what one piece weighs. With any other word nobody can tell: a can of tomatoes, a
    /// cherry tomato, a red cabbage and a chili are no 120 g tomato.
    private static let harmless = Set([
        "fresh", "proaspăt", "proaspete", "large", "medium", "small", "mare", "mari", "mic", "mici", "mediu", "medii", "medie", "ripe",
        "copt", "coapte", "red", "roșu", "roșie", "yellow", "galben", "galbenă", "white", "alb", "albă", "green", "verde", "verzi",
        "whole", "integral", "integrală", "organic", "bio", "free", "range", "de", "of", "țară", "head", "căpățână", "clove", "cățel",
    ].flatMap(FoodName.words))

    /// Prepared foods, which weigh nothing like the fresh one.
    private static let prepared = Set(
        ["paste", "pastă", "powder", "pudră", "sauce", "sos", "juice", "suc", "bulion", "dried", "uscat", "peanut", "arahide"]
            .flatMap(FoodName.words))

    /// Nil when nobody can tell, such as "1 can" in grams.
    static func convert(_ quantity: Double, _ unit: String?, of food: String, to target: PantryUnit) -> Double? {
        let unit = unit ?? PantryUnit.pc.rawValue
        if let own = PantryUnit(rawValue: unit), let same = own.convert(quantity, to: target) { return same }
        // A bunch is what one buys, so it is a piece.
        if unit == "bunch", target == .pc { return quantity }
        if let ml = millilitres(quantity, unit), let same = PantryUnit.ml.convert(ml, to: target) { return same }

        let words = FoodName.words(food)
        var rule = prepared.isDisjoint(with: words)
            ? rules.first { $0.names.contains { Set($0).isSubset(of: words) } }?.rule : nil
        rule?.piece = rules.first { $0.names.contains { name in
            Set(name).isSubset(of: words) && Set(words).subtracting(name).isSubset(of: harmless)
        } }?.rule.piece
        guard let grams = grams(quantity, unit, rule) else { return nil }
        switch target {
        case .g, .kg: return PantryUnit.g.convert(grams, to: target)
        case .ml, .l: return rule?.ml.flatMap { PantryUnit.ml.convert(grams / $0, to: target) }
        case .pc: return rule?.piece.map { grams / $0 }
        }
    }

    static func millilitres(_ quantity: Double, _ unit: String) -> Double? {
        switch unit {
        case "tsp": quantity * 5
        case "tbsp": quantity * 15
        case "cup": quantity * 250
        case "ml": quantity
        case "l": quantity * 1000
        default: nil
        }
    }

    private static func grams(_ quantity: Double, _ unit: String, _ rule: Rule?) -> Double? {
        switch unit {
        case "g": return quantity
        case "kg": return quantity * 1000
        case "pc": return rule?.piece.map { quantity * $0 }
        case "clove": return rule?.clove.map { quantity * $0 }
        case "slice": return rule?.slice.map { quantity * $0 }
        case "bunch": return quantity * 50
        case "pinch": return quantity * 0.3
        default: return millilitres(quantity, unit).flatMap { ml in rule?.ml.map { ml * $0 } }
        }
    }
}

/// Compares names of foods the way people mix them: "ouă" and "ou", "Eggs" and "egg".
enum FoodName {
    /// Plurals that change more than the ending.
    private static let irregular = [
        "cepe": "ceapa", "mere": "mar", "pere": "para", "lamai": "lamaie", "vinete": "vanata", "dovlecei": "dovlecel", "catei": "catel",
        "verze": "varza", "foi": "foaie", "leaves": "leaf", "loaves": "loaf", "halves": "half", "mari": "mare", "pastai": "pastaie",
        "macaroni": "macaroane", "tomate": "tomato",
    ]

    /// Without their ending they would be another food: apples (măr), pasta (paste), cocoa, wheat (grâu), poppy (mac), ham. Or it
    /// would be the start of another: rosé (roșii), maca (mac).
    private static let whole: Set = ["mare", "pastaie", "cocos", "gris", "mace", "hamei", "rose", "maca"]

    /// Without case, diacritics and the usual English and Romanian plural endings. An "o" is never one: pesto isn't
    /// "pește", and orzo isn't "orz".
    static func words(_ name: String) -> [String] {
        PantryMatch.key(name).split(separator: " ").map { word in
            var word = irregular[String(word)] ?? String(word)
            if whole.contains(word) { return word }
            if word.count > 3, word.hasSuffix("s") { word.removeLast() }
            for _ in 0..<2 where word.count > 2 && "aeiuy".contains(word.last!) { word.removeLast() }
            return word
        }
    }
}
