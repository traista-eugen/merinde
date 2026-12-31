import Foundation

/// About how many grams of ingredients are on a plate ([rules](../../../../docs/portions.md#set-by-hand)). Nobody weighs them, so
/// when one that may be heavy can't be told, there is no number at all.
enum PlateWeight {
    /// Grams of an amount for so many servings. Nil when nobody can tell.
    static func grams(_ quantity: Double, _ unit: String?, of food: String, servings: Int) -> Double? {
        let unit = unit ?? "pc"
        switch unit {
        case "g", "kg", "pinch":
            return KitchenMeasure.convert(quantity, unit, of: food, to: .g)
        case "bunch":
            // Only herbs: one of asparagus is ten times as heavy.
            return isSeasoning(food, isCounted: true) ? KitchenMeasure.convert(quantity, unit, of: food, to: .g) : nil
        case "pc", "slice", "clove":
            if let grams = KitchenMeasure.convert(quantity, unit, of: food, to: .g) { return grams }
            // A few grams at most.
            return unit == "clove" || isSeasoning(food, isCounted: true) ? 0 : nil
        default:
            guard let ml = KitchenMeasure.millilitres(quantity, unit) else { return nil }
            if let density = density(of: food) { return ml * density }
            // What is unknown is taken for a liquid when it is in ml, or when it is a spoon each: a few grams more or less. A
            // cup of leaves is no 250 g.
            return ["ml", "l"].contains(unit) || unit != "cup" && ml <= 15 * Double(servings) ? ml : nil
        }
    }

    // MARK: Which food it is

    /// What the food itself is: "oil for frying" is oil, "rice noodles" are no rice, and "macrou cu piper" is no pepper.
    /// English says it last and Romanian first.
    private struct Names {
        let english: Set<[String]>, romanian: Set<[String]>

        init(english: [String], romanian: [String]) {
            (self.english, self.romanian) = (Set(english.map(FoodName.words)), Set(romanian.map(FoodName.words)))
        }

        func contains(_ food: String) -> Bool {
            let words = FoodName.words(PlateWeight.itself(food))
            return english.contains { words.suffix($0.count) == $0[...] } || romanian.contains { words.prefix($0.count) == $0[...] }
        }
    }

    /// Without what it is for, comes with or is done to it.
    private static func itself(_ food: String) -> String {
        let name = food.split { ",(;".contains($0) }.first.map(String.init) ?? food
        return upTo(["for", "to", "in", "with", "from", "pentru", "dupa", "la", "cu", "din"], name)
    }

    private static func upTo(_ stops: Set<String>, _ food: String) -> String {
        let words = self.words(food)
        guard let first = words.first else { return "" }
        return ([first] + words.dropFirst().prefix { !stops.contains($0) }).joined(separator: " ")
    }

    private static func words(_ text: String) -> [String] {
        let key = PantryMatch.key(text), rest = "restul de "
        return (key.hasPrefix(rest) ? String(key.dropFirst(rest.count)) : key).split(separator: " ").map(String.init)
    }

    /// Grams per ml of what is poured or spooned. The first that fits counts.
    private static let densities: [(names: Names, grams: Double)] = [
        (Names(english: ["breadcrumbs"], romanian: ["pesmet"]), 0.45),
        (Names(english: ["flour"], romanian: ["făină"]), 0.53),
        (Names(english: ["sugar", "rice"], romanian: ["zahăr", "orez"]), 0.85),
        (Names(english: ["cocoa", "cocoa powder", "oats"], romanian: ["cacao", "fulgi de ovăz"]), 0.4),
        (Names(english: ["salt"], romanian: ["sare"]), 1.2),
        (Names(english: ["honey"], romanian: ["miere"]), 1.4),
        (Names(english: ["butter"], romanian: ["unt"]), 0.92),
        (Names(
            english: [
                "milk", "buttermilk", "yogurt", "yoghurt", "cream", "water", "stock", "broth", "bouillon", "wine", "beer", "juice", "vinegar",
                "passata", "sauce", "puree",
            ],
            romanian: ["lapte", "iaurt", "smântână", "apă", "supă", "bulion", "vin", "bere", "suc", "oțet", "sos", "borș", "piure"]), 1),
    ]

    /// Much lighter than what they are named after: icing sugar, puffed rice, ice cream.
    private static let lighter = Set(
        ["powder", "powdered", "icing", "praf", "pudră", "puffed", "expandat", "cauliflower", "conopidă", "ice"].flatMap(FoodName.words))

    private static func density(of food: String) -> Double? {
        if isOil(food) { return 0.92 }
        let found = densities.first { $0.names.contains(food) }?.grams
        return found == 0.4 || lighter.isDisjoint(with: FoodName.words(food)) ? found : nil
    }

    /// Oil and lard, as the server tells them apart for the calories (`isOil` in `nutrition.go`): "oil for frying", and not
    /// "tuna in oil".
    static func isOil(_ food: String) -> Bool {
        let words = words(food)
        if let first = words.first, ["ulei", "uleiul", "uleiuri", "untura"].contains(first) { return true }
        guard let oil = words.firstIndex(where: { ["in", "with", "oil", "oils", "lard"].contains($0) }), !["in", "with"].contains(words[oil])
        else { return false }
        return oil + 1 == words.count || !["packed", "cured"].contains(words[oil + 1])
    }

    // MARK: Seasonings

    /// What nobody notices on a plate: herbs, spices, and what goes in "to taste". The whole name has to be that.
    static func isSeasoning(_ food: String, isCounted: Bool = false) -> Bool {
        let name = upTo(["for", "to", "pentru", "dupa", "la"], food)
        var words = Set(FoodName.words(name))
        let ardei = FoodName.words("ardei")[0]
        // A chilli, and "boia de ardei" is paprika.
        if words.contains(ardei), words.contains(FoodName.words("iute")[0]) { words = words.subtracting([ardei]).union(chillies) }
        if words.contains(ardei), words.contains(FoodName.words("boia")[0]) { words.remove(ardei) }
        if !words.isDisjoint(with: chillies) {
            words.subtract(colours)
        } else if words.contains("pepper"), isCounted || self.words(name).contains("peppers") || !words.isDisjoint(with: vegetable) {
            return false
        }
        return !words.isDisjoint(with: seasonings) && words.isSubset(of: seasonings.union(plain))
    }

    private static let chillies = Set(["chili", "chilli"].flatMap(FoodName.words))
    private static let colours = Set(["red", "green", "roșu", "roșii", "verde", "verzi"].flatMap(FoodName.words))
    /// With one of these, "pepper" is the vegetable.
    private static let vegetable = Set(["sweet", "chopped", "finely", "fresh", "mixed"].flatMap(FoodName.words))

    private static let seasonings = Set([
        "salt", "sare", "pepper", "peppercorn", "piper", "chili", "chilli", "cayenne", "paprika", "boia", "cumin", "chimen", "chimion", "curry",
        "turmeric", "curcuma", "cinnamon", "scorțișoară", "nutmeg", "nucșoară", "cloves", "cuișoare", "allspice", "ienibahar", "anise", "anason",
        "saffron", "șofran", "vanilla", "vanilie", "sesame", "susan", "bay", "dafin", "basil", "busuioc", "mint", "mentă", "parsley", "pătrunjel",
        "dill", "mărar", "coriander", "cilantro", "coriandru", "thyme", "cimbru", "rosemary", "rozmarin", "sage", "salvie", "oregano", "marjoram",
        "maghiran", "tarragon", "tarhon", "lovage", "leuștean", "chives", "arpagic", "garlic", "usturoi", "herbs", "ierburi", "verdeață",
        "verdețuri", "spices", "condimente", "mirodenii", "seasoning", "sugar", "zahăr", "vinegar", "oțet",
    ].flatMap(FoodName.words))

    /// Words that make none of them heavier.
    private static let plain = Set([
        "and", "or", "of", "the", "și", "sau", "de", "fresh", "proaspăt", "proaspătă", "proaspete", "dried", "uscat", "uscată", "ground", "freshly",
        "măcinat", "măcinată", "crushed", "pisat", "chopped", "finely", "tocat", "tocată", "black", "negru", "white", "alb", "boabe", "seeds",
        "semințe", "leaf", "leaves", "foi", "foaie", "frunze", "frunză", "sprig", "sprigs", "fir", "fire", "crenguță", "crenguțe", "stick", "baton",
        "pod", "păstaie", "star", "stelat", "flakes", "fulgi", "powder", "pudră", "sweet", "dulce", "hot", "iute", "smoked", "afumată", "sea",
        "marină", "coarse", "fine", "optional", "opțional", "mixed", "aromatice", "clove", "cățel",
    ].flatMap(FoodName.words))

    // MARK: Water and stock

    private static let water = Names(english: ["water"], romanian: ["apă"])
    private static let stock = Names(english: ["stock", "broth", "bouillon"], romanian: ["supă", "fond"])
    /// Any word of their names: what follows says what it is for.
    private static let liquids = Set(["water", "stock", "broth", "bouillon", "apă", "supă", "fond"].flatMap(FoodName.words))
    private static let soups = Set([
        "soup", "stew", "broth", "chowder", "goulash", "minestrone", "borscht", "ramen", "supă", "ciorbă", "borș", "tocană", "tocăniță", "zeamă",
        "gulaș",
    ].flatMap(FoodName.words))
    private static let absorbing = Names(
        english: [
            "rice", "polenta", "cornmeal", "couscous", "bulgur", "quinoa", "lentils", "barley", "oats", "flour", "semolina", "buckwheat", "millet",
        ],
        romanian: ["orez", "mălai", "cușcuș", "linte", "arpacaș", "orz", "fulgi de ovăz", "făină", "griș", "hrișcă", "mei"])

    /// Words after "water" or "stock" that say it is thrown away.
    private static let boils = Set([
        "boil", "boiling", "cook", "cooking", "blanch", "blanching", "soak", "soaking", "poach", "poaching", "steam", "steaming", "pasta", "fiert",
        "fierbere", "fierbe", "opărit", "înmuiat", "paste",
    ].flatMap(FoodName.words))

    /// Whether the water and stock of a dish end up on the plate. In a soup, a dough or with rice they do; what pasta boils or
    /// fish poaches in is poured away. When nobody can tell, they don't count as known.
    static func staysIn(_ content: RecipeContent, title: String) -> Bool {
        let waters = content.ingredients.filter { water.contains($0.name) }, stocks = content.ingredients.filter { stock.contains($0.name) }
        let servings = Double(max(content.servings, 1))
        func isForBoiling(_ food: String) -> Bool {
            let after = FoodName.words(food).drop { !liquids.contains($0) }
            return !boils.isDisjoint(with: after.dropFirst())
        }
        guard !(waters + stocks).contains(where: { isForBoiling($0.name) }) else { return false }
        let ofWater = grams(waters, content.servings), ml = ofWater + grams(stocks, content.servings)
        // A glass for a sauce or a dough.
        if ml <= 100 * servings { return true }
        let drains = content.steps.contains { step in
            words(step).contains { word in ["drain", "strain", "colander", "scurg", "scurs", "strecur", "strecoar"].contains { word.hasPrefix($0) } }
        }
        guard !drains else { return false }
        // A little more of stock, which is rarely thrown away.
        if ofWater <= 100 * servings, ml <= 150 * servings { return true }
        if !soups.isDisjoint(with: FoodName.words(title)) { return ml <= 750 * servings }
        // Polenta takes the most, about four times its weight.
        return ml <= 4 * grams(content.ingredients.filter { absorbing.contains($0.name) }, content.servings)
    }

    /// Of those that can be weighed.
    private static func grams(_ ingredients: [Ingredient], _ servings: Int) -> Double {
        ingredients.compactMap { one in one.quantity.flatMap { grams($0, one.unit, of: one.name, servings: servings) } }.reduce(0, +)
    }
}

extension RecipeContent {
    /// About how many grams of ingredients a serving has, raw as they are in the list. Nil when one that may be heavy can't be
    /// weighed: a plate without the chicken would only mislead. The title tells whether it is a soup.
    func gramsPerServing(title: String) -> Double? {
        var total = 0.0, oil = 0.0
        for ingredient in ingredients {
            let isOil = PlateWeight.isOil(ingredient.name)
            guard let quantity = ingredient.quantity else {
                if isOil || PlateWeight.isSeasoning(ingredient.name) { continue }
                return nil
            }
            guard let grams = PlateWeight.grams(quantity, ingredient.unit, of: ingredient.name, servings: servings) else { return nil }
            if isOil { oil += grams } else { total += grams }
        }
        guard total > 0, PlateWeight.staysIn(self, title: title) else { return nil }
        // The rest of what something fries in stays in the pan, as for the calories.
        return total / Double(max(servings, 1)) + min(oil / Double(max(servings, 1)), 27)
    }
}
