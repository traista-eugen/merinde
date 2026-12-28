#if DEBUG
import Foundation

/// Made-up recipes for SwiftUI previews and sample mode (`SampleMode`). Words in the request pick the
/// answer: "nuts" or "nuci" conflicts with Mihai's allergy (until he isn't eating or it says "without"
/// or "fără"), "kiwi" can't be checked, "fail" and "garbled" fail. Debug builds only.
actor PreviewRecipeService: RecipeService {
    private var saved: [Recipe]
    /// Older versions, newest first, by variant.
    private var older: [RecipeVariant.ID: [RecipeVersion]] = [:]
    private let delay: Duration

    init(empty: Bool = false, delay: Duration = .seconds(3)) {
        saved = empty ? [] : Self.samples
        if !empty, let variant = Self.samples.first?.original { older[variant.id] = Self.olderVersions() }
        self.delay = delay
    }

    func recipes() async throws -> [Recipe] { saved }

    func generate(_ request: RecipeRequest, _ call: AICall) async throws -> GeneratedRecipe {
        let language = call.language
        try await Task.sleep(for: delay)
        let text = request.text.lowercased()
        if text.contains("fail") { throw AIFailure.interrupted }
        if text.contains("garbled") { throw AIFailure.unusableAnswer }

        let eaters = Self.eaters(request.eaters)
        let kiwi = text.contains("kiwi") ? [MemberCheck(userID: Self.ioana, unchecked: ["kiwi"])] : []

        let asksForNuts = text.contains("nuts") || text.contains("nuci")
        let leavesOut = text.contains("without") || text.contains("fără")
        if asksForNuts, !leavesOut, eaters.contains(Self.mihai) {
            return GeneratedRecipe(
                title: language == "ro" ? "Păstrăv la cuptor cu migdale" : "Baked trout with lemon and almonds", cover: 5,
                content: Self.trout(language), saved: nil, eaters: eaters,
                checks: Self.checks(Self.trout(language), for: eaters) + kiwi)
        }
        let content = Self.pie(language, servings: request.servings)
        var recipe = Self.recipe(language == "ro" ? "Plăcintă cu spanac și telemea" : "Spinach and telemea pie", 2, content)
        recipe.variants[0].current.checks += kiwi
        saved.append(recipe)
        return GeneratedRecipe(
            title: recipe.title, cover: recipe.cover, content: content, saved: recipe, eaters: eaters,
            checks: recipe.variants[0].current.checks)
    }

    /// "fail" fails, "nuts" or "nuci" breaks Mihai's allergy, "someone" was changed meanwhile; anything else
    /// leaves out a third of the first ingredient and changes the last step.
    func edit(_ request: RecipeEditRequest, _ call: AICall) async throws -> RecipeEditResult {
        let language = call.language
        try await Task.sleep(for: delay)
        let text = request.text.lowercased()
        if text.contains("fail") { throw AIFailure.interrupted }
        if text.contains("someone") { throw AIFailure.changed }
        let eaters = Self.eaters(request.eaters)
        if text.contains("nuts") || text.contains("nuci"), eaters.contains(Self.mihai) {
            return RecipeEditResult(
                version: nil, highlights: RecipeHighlights(), eaters: eaters,
                checks: Self.nuts)
        }
        for index in saved.indices {
            for place in saved[index].variants.indices where saved[index].variants[place].id == request.variantID {
                let old = saved[index].variants[place].current
                var ingredients = old.content.ingredients
                let first = ingredients[0]
                ingredients[0] = Ingredient(
                    name: first.name, quantity: first.quantity.map { ($0 * 2 / 3).rounded() }, unit: first.unit,
                    allergens: first.allergens, productID: first.productID)
                let step = language == "ro" ? "Gătește în tigaie, acoperit, 12 minute pe fiecare parte." : "Cook covered in a pan for 12 minutes on each side."
                let content = RecipeContent(
                    servings: old.content.servings, totalMinutes: 35, ingredients: ingredients,
                    steps: old.content.steps.dropLast() + [step])
                let new = RecipeVersion(
                    id: UUID(), number: old.number + 1, content: content, createdBy: PreviewHouseholdService.me, createdAt: Date(),
                    changeNote: language == "ro" ? "Gătită în tigaie, nu la cuptor" : "Cooked in a pan instead of the oven", checks: Self.checks(content))
                older[request.variantID, default: []].insert(old, at: 0)
                saved[index].variants[place].current = new
                return RecipeEditResult(
                    version: new, highlights: RecipeHighlights(ingredients: [0], steps: [content.steps.count - 1]),
                    eaters: eaters, checks: [])
            }
        }
        throw AIFailure.unavailable
    }

    /// The same words pick the outcome; the variant leaves out the ingredients the request names, or else
    /// the last one with an allergen.
    func makeVariant(_ request: RecipeEditRequest, _ call: AICall) async throws -> NewVariantResult {
        let language = call.language
        try await Task.sleep(for: delay)
        let text = request.text.lowercased()
        if text.contains("fail") { throw AIFailure.interrupted }
        let eaters = Self.eaters(request.eaters)
        if text.hasPrefix("cu nuci") || text.hasPrefix("with nuts"), eaters.contains(Self.mihai) {
            return NewVariantResult(
                variant: nil, eaters: eaters,
                checks: Self.nuts)
        }
        guard let index = saved.firstIndex(where: { $0.variants.contains { $0.id == request.variantID } }),
            let old = saved[index].variants.first(where: { $0.id == request.variantID })?.current.content
        else { throw AIFailure.unavailable }
        let named = old.ingredients.filter { text.contains($0.name.lowercased()) }
        let left = named.isEmpty ? old.ingredients.filter { !$0.allergens.isEmpty }.suffix(1) : named[...]
        let content = RecipeContent(
            servings: old.servings, totalMinutes: old.totalMinutes, ingredients: old.ingredients.filter { !left.contains($0) }, steps: old.steps)
        let name = request.text.prefix(1).uppercased() + request.text.dropFirst().prefix(RecipeVariant.maxNameLength - 1)
        let without = left.map(\.name).formatted(.list(type: .and))
        let variant = RecipeVariant(
            id: UUID(), name: name,
            current: RecipeVersion(
                id: UUID(), number: 1, content: content, createdBy: PreviewHouseholdService.me, createdAt: Date(),
                changeNote: language == "ro" ? "Fără \(without)" : "Leaves out the \(without)", checks: Self.checks(content)))
        saved[index].variants.append(variant)
        return NewVariantResult(variant: variant, eaters: eaters, checks: [])
    }

    func rename(variant id: RecipeVariant.ID, to name: String) async throws {
        for index in saved.indices {
            for place in saved[index].variants.indices where saved[index].variants[place].id == id {
                saved[index].variants[place].name = name
            }
        }
    }

    func setFavourite(_ isFavourite: Bool, variant id: RecipeVariant.ID) async throws {
        for index in saved.indices {
            for place in saved[index].variants.indices where saved[index].variants[place].id == id {
                saved[index].variants[place].isFavourite = isFavourite
            }
        }
    }

    func delete(variant id: RecipeVariant.ID) async throws {
        for index in saved.indices { saved[index].variants.removeAll { $0.id == id } }
    }

    func stop(_ call: AICall) async throws -> Bool { true }

    private static func eaters(_ chosen: Set<UUID>?) -> [UUID] {
        PreviewHouseholdService.sample.members.map(\.userID).filter { chosen?.contains($0) ?? true }
    }

    private static let ioana = PreviewHouseholdService.sample.members[1].userID
    static let mihai = PreviewHouseholdService.sample.members[2].userID
    /// A change that would add nuts.
    private static let nuts = [
        MemberCheck(userID: mihai, conflicts: [AllergyConflict(allergy: "nuts", allergen: "nuts", ingredient: 0, step: nil, text: "nuts")]),
    ]

    /// By the allergens of each ingredient only; the server looks further.
    private static func checks(_ content: RecipeContent, for eaters: [UUID]? = nil) -> [MemberCheck] {
        PreviewHouseholdService.sample.members.filter { !$0.needs.allergies.isEmpty && eaters?.contains($0.userID) ?? true }.map { member in
            MemberCheck(userID: member.userID, conflicts: member.needs.allergies.flatMap { allergy in
                content.ingredients.enumerated().filter { $0.element.allergens.contains(allergy) }.map {
                    AllergyConflict(allergy: allergy, allergen: allergy, ingredient: $0.offset, step: nil, text: $0.element.name)
                }
            })
        }
    }

    func delete(recipe id: UUID) async throws { saved.removeAll { $0.id == id } }

    func versions(of variant: RecipeVariant.ID) async throws -> [RecipeVersion] {
        try await Task.sleep(for: .milliseconds(400))
        let current = saved.flatMap(\.variants).first { $0.id == variant }.map { [$0.current] } ?? []
        return current + (older[variant] ?? [])
    }

    func restore(_ id: RecipeVersion.ID, in variant: RecipeVariant.ID, over current: RecipeVersion.ID) async throws -> RecipeVersion {
        try await Task.sleep(for: .milliseconds(400))
        for index in saved.indices {
            for place in saved[index].variants.indices {
                let variant = saved[index].variants[place]
                guard let version = ([variant.current] + (older[variant.id] ?? [])).first(where: { $0.id == id }) else { continue }
                let new = RecipeVersion(
                    id: UUID(), number: variant.current.number + 1, content: version.content,
                    createdBy: PreviewHouseholdService.me, createdAt: Date(), changeNote: ChangeNote.restored(version.number), checks: version.checks)
                older[variant.id, default: []].insert(variant.current, at: 0)
                saved[index].variants[place].current = new
                return new
            }
        }
        throw AIFailure.unavailable
    }

    /// The recipe of the next planned meal: a saved one, then new ones, which are saved too.
    func nextForPlan() -> RecipeVariant.ID {
        let ro = AppLocale.language == "ro"
        defer { planned += 1 }
        switch planned % 4 {
        case 0 where !saved.isEmpty: return saved[0].variants[0].id
        case 1:
            return add(ro ? "Omletă cu spanac" : "Spinach omelette", 2, [
                Self.item(ro ? "ouă" : "eggs", 4, "pc", "eggs"), Self.item(ro ? "spanac" : "spinach", 200, "g"),
                Self.item(ro ? "telemea" : "telemea cheese", 100, "g", "milk"), Self.item(ro ? "sare" : "salt", nil, nil),
            ])
        case 2:
            return add(ro ? "Pilaf cu pui" : "Chicken pilaf", 5, [
                Self.item(ro ? "piept de pui" : "chicken breast", 500, "g"), Self.item(ro ? "orez" : "rice", 300, "g"),
                Self.item(ro ? "ceapă" : "onion", 1, "pc"), Self.item(ro ? "morcov" : "carrot", 2, "pc"),
            ])
        default:
            return add(ro ? "Orez cu lapte" : "Rice pudding", 6, [
                Self.item(ro ? "orez" : "rice", 200, "g"), Self.item(ro ? "lapte" : "milk", 1, "l", "milk"), Self.item(ro ? "zahăr" : "sugar", 3, "tbsp"),
            ])
        }
    }

    private var planned = 0

    private func add(_ title: String, _ cover: Int, _ ingredients: [Ingredient]) -> RecipeVariant.ID {
        let steps = AppLocale.language == "ro" ? ["Pregătește ingredientele.", "Gătește 20 de minute."] : ["Prepare the ingredients.", "Cook for 20 minutes."]
        let recipe = Self.recipe(title, cover, RecipeContent(servings: 3, totalMinutes: 30, ingredients: ingredients, steps: steps))
        saved.append(recipe)
        return recipe.variants[0].id
    }

    func pantrySummary(today: Day) async throws -> PantrySummary {
        PantrySummary(itemCount: 23, expiringSoon: ["spanac", "iaurt", "mărar"])
    }

    static let samples: [Recipe] = {
        let language = AppLocale.language
        let ro = language == "ro"
        return [
            recipe(ro ? "Ciorbă de pui" : "Chicken ciorbă", 1, pie(language, servings: 6), hoursAgo: 5, number: 3, note: ro ? "Mai multe porții, pentru duminică" : "More servings, for Sunday"),
            recipe(ro ? "Iahnie de fasole" : "White bean stew", 3, pie(language, servings: 4), hoursAgo: 30),
            recipe(ro ? "Păstrăv la cuptor cu migdale" : "Baked trout with almonds", 4, trout(language), hoursAgo: 60),
        ]
    }()

    private static func olderVersions() -> [RecipeVersion] {
        let language = AppLocale.language
        let ro = language == "ro"
        return [
            RecipeVersion(
                id: UUID(), number: 2, content: pie(language, servings: 4), createdBy: PreviewHouseholdService.sample.members.last?.userID,
                createdAt: Date().addingTimeInterval(-26 * 3600), changeNote: ro ? "Cu telemea în loc de smântână" : "Telemea instead of cream",
                checks: checks(pie(language, servings: 4))),
            RecipeVersion(
                id: UUID(), number: 1, content: trout(language), createdBy: PreviewHouseholdService.me,
                createdAt: Date().addingTimeInterval(-90 * 3600), changeNote: "Written from \"\(ro ? "ciorbă ca la mama" : "soup like my mum makes")\"",
                checks: checks(trout(language))),
        ]
    }

    private static func recipe(
        _ title: String, _ cover: Int, _ content: RecipeContent, hoursAgo: Double = 0, number: Int = 1, note: String? = nil
    ) -> Recipe {
        Recipe(
            id: UUID(), title: title, cover: cover,
            variants: [
                RecipeVariant(
                    id: UUID(), name: "Original",
                    current: RecipeVersion(
                        id: UUID(), number: number, content: content, createdBy: PreviewHouseholdService.me,
                        createdAt: Date().addingTimeInterval(-hoursAgo * 3600), changeNote: note, checks: checks(content)))
            ])
    }

    private static func item(_ name: String, _ quantity: Double?, _ unit: String?, pantry: Bool = false, _ allergens: String...) -> Ingredient {
        Ingredient(name: name, quantity: quantity, unit: unit, allergens: allergens, productID: pantry ? UUID() : nil)
    }

    private static func pie(_ language: String, servings: Int) -> RecipeContent {
        language == "ro"
            ? RecipeContent(
                servings: servings, totalMinutes: 50,
                ingredients: [
                    item("spanac", 500, "g", pantry: true), item("telemea", 250, "g", pantry: true, "milk"),
                    item("ouă", 3, "pc", pantry: true, "eggs"), item("mărar", 1, "bunch", pantry: true),
                    item("usturoi", 2, "clove"), item("ulei", 2, "tbsp"), item("foi de plăcintă", 1.5, "kg", "gluten"), item("sare", nil, nil),
                ],
                steps: [
                    "Încălzește cuptorul la 190 °C.", "Călește spanacul cu usturoiul în ulei, până se înmoaie, apoi lasă-l să se răcească.",
                    "Amestecă spanacul cu telemeaua, ouăle și mărarul.", "Întinde umplutura între foi și coace 35 de minute, până se rumenește.",
                ])
            : RecipeContent(
                servings: servings, totalMinutes: 50,
                ingredients: [
                    item("spinach", 500, "g", pantry: true), item("telemea cheese", 250, "g", pantry: true, "milk"),
                    item("eggs", 3, "pc", pantry: true, "eggs"), item("dill", 1, "bunch", pantry: true),
                    item("garlic", 2, "clove"), item("oil", 2, "tbsp"), item("filo sheets", 1.5, "kg", "gluten"), item("salt", nil, nil),
                ],
                steps: [
                    "Heat the oven to 190 °C.", "Soften the spinach with the garlic in the oil, then let it cool.",
                    "Mix the spinach with the telemea, eggs and dill.", "Spread the filling between the sheets and bake for 35 minutes, until golden.",
                ])
    }

    private static func trout(_ language: String) -> RecipeContent {
        language == "ro"
            ? RecipeContent(
                servings: 4, totalMinutes: 35,
                ingredients: [item("file de păstrăv", 4, "pc", pantry: true, "fish"), item("migdale", 35, "g", "nuts"), item("unt", 0.5, "tbsp", "milk"), item("lămâie", 1, "pc")],
                steps: ["Încălzește cuptorul la 200 °C.", "Pune peștele în tavă cu untul și lămâia.", "Presară migdalele și coace 20 de minute."])
            : RecipeContent(
                servings: 4, totalMinutes: 35,
                ingredients: [item("trout fillets", 4, "pc", pantry: true, "fish"), item("flaked almonds", 35, "g", "nuts"), item("butter", 0.5, "tbsp", "milk"), item("lemon", 1, "pc")],
                steps: ["Heat the oven to 200 °C.", "Lay the fish in a dish with the butter and lemon.", "Scatter the almonds and bake for 20 minutes."])
    }
}
#endif
