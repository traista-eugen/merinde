#if DEBUG
import Foundation

/// Made-up recipes for SwiftUI previews and sample mode (`SampleMode`). Words in the request pick the
/// answer: "nuts" or "nuci" conflicts with Mihai's allergy (until he isn't eating or it says "without"
/// or "fără"), "kiwi" can't be checked, "fail" and "garbled" fail. The bean stew and the trout have no step times yet:
/// adding them works for the stew, and for the trout the second time. The soup has its nutrition; the others get it when asked,
/// the trout without its lemon. Debug builds only.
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
                content: Self.trout(language), times: Self.troutTimes, saved: nil, eaters: eaters,
                checks: Self.checks(Self.trout(language), for: eaters) + kiwi)
        }
        let content = Self.pie(language, servings: request.servings)
        var recipe = Self.recipe(language == "ro" ? "Plăcintă cu spanac și telemea" : "Spinach and telemea pie", 2, content, Self.pieTimes)
        recipe.variants[0].current.checks += kiwi
        saved.append(recipe)
        return GeneratedRecipe(
            title: recipe.title, cover: recipe.cover, content: content, times: Self.pieTimes, saved: recipe, eaters: eaters,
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
                let others = old.content.steps.count - 1, total = others * 10 + 25
                let times = Self.times(total, total, Array(repeating: Self.step(10), count: others) + [Self.step(25)])
                let content = RecipeContent(
                    servings: old.content.servings, totalMinutes: total, ingredients: ingredients,
                    steps: old.content.steps.dropLast() + [step])
                let new = RecipeVersion(
                    id: UUID(), number: old.number + 1, content: content, createdBy: PreviewHouseholdService.me, createdAt: Date(),
                    changeNote: language == "ro" ? "Gătită în tigaie, nu la cuptor" : "Cooked in a pan instead of the oven", checks: Self.checks(content),
                    times: times, nutrition: Self.nutrition(content, isAsked: old.nutrition?.canAsk == false),
                    photos: Self.carried(old.photos, from: old.content.steps, to: content.steps))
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
            let version = saved[index].variants.first(where: { $0.id == request.variantID })?.current
        else { throw AIFailure.unavailable }
        let old = version.content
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
                changeNote: language == "ro" ? "Fără \(without)" : "Leaves out the \(without)", checks: Self.checks(content),
                times: version.times, nutrition: Self.nutrition(content, isAsked: version.nutrition?.canAsk == false), photos: version.photos))
        saved[index].variants.append(variant)
        return NewVariantResult(variant: variant, eaters: eaters, checks: [])
    }

    func addStepTimes(to variant: RecipeVariant.ID, version: Int, _ call: AICall) async throws -> RecipeVersion {
        try await Task.sleep(for: delay)
        for index in saved.indices {
            for place in saved[index].variants.indices where saved[index].variants[place].id == variant {
                let steps = saved[index].variants[place].current.content.steps.count
                if steps == Self.troutTimes.steps.count, !failedToTime {
                    failedToTime = true
                    throw AIFailure.unusableAnswer
                }
                saved[index].variants[place].current.times = steps == Self.troutTimes.steps.count ? Self.troutTimes : Self.pieTimes
                return saved[index].variants[place].current
            }
        }
        throw AIFailure.changed
    }

    private var failedToTime = false

    func nutrition(of versions: [RecipeVersion.ID], _ call: AICall) async throws -> NutritionAnswer {
        try await Task.sleep(for: delay)
        var answer = NutritionAnswer()
        for index in saved.indices {
            for place in saved[index].variants.indices where versions.contains(saved[index].variants[place].current.id) {
                let nutrition = Self.nutrition(saved[index].variants[place].current.content, isAsked: true)
                saved[index].variants[place].current.nutrition = nutrition
                answer.versions[saved[index].variants[place].current.id] = nutrition
            }
        }
        return answer
    }

    /// Made up, but the same for the same food.
    private static func nutrition(_ content: RecipeContent, isAsked: Bool) -> RecipeNutrition {
        guard isAsked else { return RecipeNutrition(isEstimated: true, canAsk: true, lines: content.ingredients.map { _ in .init(missing: .notEstimated) }) }
        var values = RecipeNutrition.Values(), isIncomplete = false
        let lines = content.ingredients.map { ingredient -> RecipeNutrition.Line in
            guard let quantity = ingredient.quantity else { return .init(source: .estimate, isEstimated: true, kcal: 0) }
            if ["lămâie", "lemon"].contains(ingredient.name) {
                isIncomplete = true
                return .init(missing: .noWeight)
            }
            let grams = quantity * (["g": 1, "ml": 1, "kg": 1000, "l": 1000, "clove": 4, "tbsp": 14, "bunch": 30][ingredient.unit ?? ""] ?? 60)
            let one = grams / Double(content.servings), isOil = ["ulei", "oil"].contains(ingredient.name), kcal = one * (isOil ? 8.8 : 1.4)
            values.kcal += kcal
            values.protein += isOil ? 0 : one * 0.08
            values.carbs += isOil ? 0 : one * 0.12
            values.fat += isOil ? one : one * 0.06
            values.saturated += one * 0.02
            return .init(source: ingredient.productID == nil ? .estimate : .openFoodFacts, isEstimated: ingredient.productID == nil, kcal: kcal)
        }
        return RecipeNutrition(perServing: values, isEstimated: true, isIncomplete: isIncomplete, lines: lines)
    }

    func rename(variant id: RecipeVariant.ID, to name: String) async throws {
        for index in saved.indices {
            for place in saved[index].variants.indices where saved[index].variants[place].id == id {
                saved[index].variants[place].name = name
            }
        }
    }

    func setCover(_ photo: UUID?, at place: CoverPlace, replaces: UUID?) throws {
        guard let index = saved.firstIndex(where: { $0.id == place.recipe }) else { throw APIError.refused(.gone) }
        let variant: Int? = if case .variant(let id, _) = place { saved[index].variants.firstIndex { $0.id == id } } else { nil }
        let now = variant.map { saved[index].variants[$0].coverPhoto } ?? saved[index].coverPhoto
        guard now == replaces || now == photo else { throw APIError.refused(.changed) }
        if let variant { saved[index].variants[variant].coverPhoto = photo } else { saved[index].coverPhoto = photo }
    }

    // MARK: Photos on the steps

    func add(_ photo: UUID, to place: StepPlace, caption: String?) throws -> VariantPhotos {
        try editPhotos(of: place.variant) { version, photos in
            guard !photos.contains(where: { $0.id == photo }) else { return }
            let step = place.step(in: version).flatMap { step in photos.count { $0.step == step } < StepPhoto.maxPerStep ? step : nil }
            photos.append(StepPhoto(id: photo, step: step, caption: caption, createdBy: PreviewHouseholdService.me, createdAt: Date()))
        }
    }

    func move(_ photo: UUID, in variant: UUID, version: UUID, to step: Int?) throws -> VariantPhotos {
        try editPhotos(of: variant) { current, photos in
            guard current.id == version, let index = photos.firstIndex(where: { $0.id == photo }) else { throw APIError.refused(.changed) }
            let old = photos.remove(at: index)
            photos.append(StepPhoto(id: old.id, step: step, caption: old.caption, createdBy: old.createdBy, createdAt: old.createdAt))
        }
    }

    func takeOff(_ photo: UUID, from variant: UUID) throws -> VariantPhotos {
        try editPhotos(of: variant) { _, photos in photos.removeAll { $0.id == photo } }
    }

    func setCaption(_ caption: String?, of photo: UUID) {
        for index in saved.indices {
            for place in saved[index].variants.indices {
                for at in saved[index].variants[place].current.photos.indices where saved[index].variants[place].current.photos[at].id == photo {
                    saved[index].variants[place].current.photos[at].caption = caption
                }
            }
        }
    }

    func deletePhoto(_ photo: UUID) {
        for index in saved.indices {
            if saved[index].coverPhoto == photo { saved[index].coverPhoto = nil }
            for place in saved[index].variants.indices {
                if saved[index].variants[place].coverPhoto == photo { saved[index].variants[place].coverPhoto = nil }
                saved[index].variants[place].current.photos.removeAll { $0.id == photo }
            }
        }
    }

    /// Those without a step go last.
    private func editPhotos(of variant: UUID, _ change: (RecipeVersion, inout [StepPhoto]) throws -> Void) throws -> VariantPhotos {
        for index in saved.indices {
            guard let place = saved[index].variants.firstIndex(where: { $0.id == variant }) else { continue }
            var version = saved[index].variants[place].current, photos = version.photos
            try change(version, &photos)
            version.photos = photos.filter { $0.step != nil } + photos.filter { $0.step == nil }
            saved[index].variants[place].current = version
            return VariantPhotos(version: version.id, photos: version.photos, cover: saved[index].variants[place].coverPhoto)
        }
        throw APIError.refused(.gone)
    }

    /// Onto the steps with the same text; the others lose their step.
    private static func carried(_ photos: [StepPhoto], from old: [String], to new: [String]) -> [StepPhoto] {
        let all = photos.map { photo in
            let step = photo.step.flatMap { new.firstIndex(of: old[$0 - 1]) }.map { $0 + 1 }
            return StepPhoto(id: photo.id, step: step, caption: photo.caption, createdBy: photo.createdBy, createdAt: photo.createdAt)
        }
        return all.filter { $0.step != nil } + all.filter { $0.step == nil }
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

    static let ioana = PreviewHouseholdService.sample.members[1].userID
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
                    createdBy: PreviewHouseholdService.me, createdAt: Date(), changeNote: ChangeNote.restored(version.number), checks: version.checks,
                    times: version.times, nutrition: version.nutrition,
                    photos: Self.carried(variant.current.photos, from: variant.current.content.steps, to: version.content.steps))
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

    /// For Ioana, who is vegetarian. Mihai can't have it.
    func withNuts() -> RecipeVariant.ID {
        let ro = AppLocale.language == "ro"
        return add(ro ? "Tocăniță de năut cu nuci" : "Chickpea stew with walnuts", 3, [
            Self.item(ro ? "năut" : "chickpeas", 400, "g"), Self.item(ro ? "roșii" : "tomatoes", 3, "pc"),
            Self.item(ro ? "nuci" : "walnuts", 50, "g", "nuts"), Self.item(ro ? "ceapă" : "onion", 1, "pc"),
        ])
    }

    private var planned = 0

    private func add(_ title: String, _ cover: Int, _ ingredients: [Ingredient]) -> RecipeVariant.ID {
        let steps = AppLocale.language == "ro" ? ["Pregătește ingredientele.", "Gătește 20 de minute."] : ["Prepare the ingredients.", "Cook for 20 minutes."]
        let recipe = Self.recipe(title, cover, RecipeContent(servings: 3, totalMinutes: 30, ingredients: ingredients, steps: steps), Self.times(30, 10, [Self.step(10, AppLocale.language == "ro" ? "Pregătire" : "Prep"), Self.step(20, handsOff: true)]))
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
            recipe(ro ? "Ciorbă de pui" : "Chicken ciorbă", 1, pie(language, servings: 6), pieTimes, hoursAgo: 5, number: 3, note: ro ? "Mai multe porții, pentru duminică" : "More servings, for Sunday", photo: SampleDish.ids[0], photos: samplePhotos(ro)),
            recipe(ro ? "Iahnie de fasole" : "White bean stew", 3, pie(language, servings: 4), hoursAgo: 30),
            recipe(ro ? "Păstrăv la cuptor cu migdale" : "Baked trout with almonds", 4, trout(language), hoursAgo: 60),
        ]
    }()

    private static func samplePhotos(_ ro: Bool) -> [StepPhoto] {
        let day = Date().addingTimeInterval(-26 * 3600)
        return [
            StepPhoto(id: SampleDish.ids[1], step: 3, caption: ro ? "Atât de deasă, nu mai subțire" : "This thick, not thinner", createdBy: PreviewHouseholdService.me, createdAt: day),
            StepPhoto(id: SampleDish.ids[2], step: 5, createdBy: PreviewHouseholdService.me, createdAt: day),
            StepPhoto(id: SampleDish.ids[4], step: 5, caption: ro ? "Rumenită cât trebuie" : "This brown, not darker", createdBy: ioana, createdAt: day),
        ]
    }

    private static func olderVersions() -> [RecipeVersion] {
        let language = AppLocale.language
        let ro = language == "ro"
        return [
            RecipeVersion(
                id: UUID(), number: 2, content: pie(language, servings: 4), createdBy: PreviewHouseholdService.sample.members.last?.userID,
                createdAt: Date().addingTimeInterval(-26 * 3600), changeNote: ro ? "Cu telemea în loc de smântână" : "Telemea instead of cream",
                checks: checks(pie(language, servings: 4)), nutrition: nutrition(pie(language, servings: 4), isAsked: true)),
            RecipeVersion(
                id: UUID(), number: 1, content: trout(language), createdBy: PreviewHouseholdService.me,
                createdAt: Date().addingTimeInterval(-90 * 3600), changeNote: "Written from \"\(ro ? "ciorbă ca la mama" : "soup like my mum makes")\"",
                checks: checks(trout(language)), nutrition: nutrition(trout(language), isAsked: false)),
        ]
    }

    private static func recipe(
        _ title: String, _ cover: Int, _ content: RecipeContent, _ times: RecipeTimes? = nil, hoursAgo: Double = 0, number: Int = 1, note: String? = nil, photo: UUID? = nil,
        photos: [StepPhoto] = []
    ) -> Recipe {
        Recipe(
            id: UUID(), title: title, cover: cover,
            variants: [
                RecipeVariant(
                    id: UUID(), name: "Original",
                    current: RecipeVersion(
                        id: UUID(), number: number, content: content, createdBy: PreviewHouseholdService.me,
                        createdAt: Date().addingTimeInterval(-hoursAgo * 3600), changeNote: note, checks: checks(content), times: times,
                        nutrition: nutrition(content, isAsked: number > 1), photos: photos))
            ], coverPhoto: photo)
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
                    "Amestecă spanacul cu telemeaua, ouăle și mărarul.", "Întinde umplutura între foi.",
                    "Coace 35 de minute, până se rumenește.",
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
                    "Mix the spinach with the telemea, eggs and dill.", "Spread the filling between the sheets.",
                    "Bake for 35 minutes, until golden.",
                ])
    }

    private static let pieTimes = times(65, 30, [
        step(10, named("Cuptorul", "Oven"), handsOff: true), step(15, named("Spanacul", "Spinach"), during: 1, uses: [1, 5, 6, 8]),
        step(5, named("Umplutura", "Filling"), uses: [2, 3, 4]), step(10, named("Foile", "Layers"), uses: [6, 7]),
        step(35, named("Coace", "Bake"), handsOff: true, cookThrough: true),
    ])
    private static let troutTimes = times(35, 10, [
        step(10, named("Cuptorul", "Oven"), handsOff: true), step(10, named("Tava", "Tray"), during: 1, uses: [1, 3, 4]),
        step(25, named("Coace", "Bake"), handsOff: true, uses: [2], cookThrough: true),
    ])

    private static func named(_ ro: String, _ en: String) -> String { AppLocale.language == "ro" ? ro : en }

    private static func times(_ total: Int, _ work: Int, _ steps: [RecipeTimes.Step]) -> RecipeTimes {
        RecipeTimes(totalMinutes: total, handsOnMinutes: work, steps: steps)
    }

    private static func step(_ minutes: Int, _ name: String? = nil, handsOff: Bool = false, during: Int? = nil, uses: [Int] = [], cookThrough: Bool = false) -> RecipeTimes.Step {
        RecipeTimes.Step(name: name, minutes: minutes, handsOff: handsOff, during: during, uses: uses, cookThrough: cookThrough)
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
