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

    func generate(_ request: RecipeRequest, today: Day, language: String) async throws -> GeneratedRecipe {
        try await Task.sleep(for: delay)
        let text = request.text.lowercased()
        if text.contains("fail") { throw AIFailure.interrupted }
        if text.contains("garbled") { throw AIFailure.unusableAnswer }

        let household = PreviewHouseholdService.sample
        let eaters = household.members
            .filter { request.eaters?.contains($0.userID) ?? true }
            .map { Eater(userID: $0.userID, name: $0.displayName ?? "") }
        let unchecked = text.contains("kiwi") ? [UncheckedAllergy(person: "Ioana", allergy: "kiwi")] : []

        let asksForNuts = text.contains("nuts") || text.contains("nuci")
        let leavesOut = text.contains("without") || text.contains("fără")
        if asksForNuts, !leavesOut, eaters.contains(where: { $0.name == "Mihai" }) {
            return GeneratedRecipe(
                title: language == "ro" ? "Păstrăv la cuptor cu migdale" : "Baked trout with lemon and almonds", cover: 5,
                content: Self.trout(language), saved: nil, eaters: eaters,
                conflicts: [
                    AllergyConflict(
                        person: "Mihai", allergy: "nuts", allergen: "nuts",
                        ingredient: language == "ro" ? "migdale" : "flaked almonds", foundBy: ["tag", "keyword"])
                ],
                unchecked: unchecked)
        }
        let content = Self.pie(language, servings: request.servings)
        let recipe = Self.recipe(language == "ro" ? "Plăcintă cu spanac și telemea" : "Spinach and telemea pie", 2, content)
        saved.append(recipe)
        return GeneratedRecipe(
            title: recipe.title, cover: recipe.cover, content: content, saved: recipe, eaters: eaters,
            conflicts: [], unchecked: unchecked)
    }

    func delete(recipe id: UUID) async throws { saved.removeAll { $0.id == id } }

    func versions(of variant: RecipeVariant.ID) async throws -> [RecipeVersion] {
        try await Task.sleep(for: .milliseconds(400))
        let current = saved.flatMap(\.variants).first { $0.id == variant }.map { [$0.current] } ?? []
        return current + (older[variant] ?? [])
    }

    func restore(_ version: RecipeVersion) async throws -> RecipeVersion {
        try await Task.sleep(for: .milliseconds(400))
        for index in saved.indices {
            for place in saved[index].variants.indices {
                let variant = saved[index].variants[place]
                guard version == variant.current || older[variant.id]?.contains(version) == true else { continue }
                let new = RecipeVersion(
                    id: UUID(), number: variant.current.number + 1, content: version.content,
                    createdBy: PreviewHouseholdService.me, createdAt: Date(), changeNote: ChangeNote.restored(version.number))
                older[variant.id, default: []].insert(variant.current, at: 0)
                saved[index].variants[place].current = new
                return new
            }
        }
        throw AIFailure.unavailable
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
                createdAt: Date().addingTimeInterval(-26 * 3600), changeNote: ro ? "Cu telemea în loc de smântână" : "Telemea instead of cream"),
            RecipeVersion(
                id: UUID(), number: 1, content: trout(language), createdBy: PreviewHouseholdService.me,
                createdAt: Date().addingTimeInterval(-90 * 3600), changeNote: "Written from \"\(ro ? "ciorbă ca la mama" : "soup like my mum makes")\""),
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
                        createdAt: Date().addingTimeInterval(-hoursAgo * 3600), changeNote: note))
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
