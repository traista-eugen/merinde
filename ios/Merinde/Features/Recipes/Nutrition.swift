import Foundation

/// What one serving of a recipe has, as written ([rules](../../../../docs/nutrition.md)). The server works it out each
/// time from the ingredients. What it says that can't be read counts as unknown, never as zero.
struct RecipeNutrition: Equatable, Sendable {
    /// Of one serving: kcal, and grams.
    struct Values: Equatable, Sendable {
        var kcal = 0.0
        var protein = 0.0
        var carbs = 0.0
        var fat = 0.0
        /// A part of `fat`.
        var saturated = 0.0
    }

    enum Source: String, Sendable {
        case openFoodFacts = "open_food_facts"
        case label, estimate
    }

    /// Why an ingredient isn't counted.
    enum Missing: String, Sendable {
        case noAmount = "no_amount"
        case noWeight = "no_weight"
        case noValue = "no_value"
        case notEstimated = "not_estimated"
    }

    struct Line: Equatable, Sendable {
        var source: Source?
        /// The values, some of them, or the weight.
        var isEstimated = false
        /// What it adds to a serving. Nil when it isn't counted, and then `missing` says why.
        var kcal: Double?
        /// Oil for frying, of which only a part counts.
        var isLeftInPan = false
        var missing: Missing?
    }

    /// Nil as long as a food has no estimate, and when nothing with calories could be counted.
    var perServing: Values?
    var isEstimated = false
    /// Something that matters isn't counted. The numbers never stand without saying so.
    var isIncomplete = false
    /// The AI may still tell something.
    var canAsk = false
    /// One for each ingredient.
    var lines: [Line] = []

    /// The ingredients it isn't complete without.
    func notCounted(in content: RecipeContent) -> [String] {
        guard isIncomplete else { return [] }
        return zip(content.ingredients, lines).filter { $0.1.missing != nil }.map(\.0.name).uniqued()
    }

    /// At most how many foods can still be asked about: each food is one, however often it is in the recipe.
    func open(in content: RecipeContent) -> Set<String> {
        Set(zip(content.ingredients, lines).filter { $0.1.missing == .notEstimated || $0.1.missing == .noWeight }.map { $0.0.name.lowercased() })
    }

    func fits(_ content: RecipeContent) -> Bool { !lines.isEmpty && lines.count == content.ingredients.count }
}

extension RecipeNutrition: Decodable {
    private enum CodingKeys: String, CodingKey {
        case ingredients, estimated, incomplete
        case perServing = "per_serving"
        case canAsk = "can_ask"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        perServing = try? container.decode(Values.self, forKey: .perServing)
        lines = try container.decode([Line?].self, forKey: .ingredients).map { $0 ?? Line(missing: .noValue) }
        // In doubt it isn't complete: without a reason a number would look whole.
        isIncomplete = (try? container.decode(Bool.self, forKey: .incomplete)) ?? true
            || lines.contains { $0.missing != nil && $0.missing != .noAmount }
        isEstimated = isIncomplete || (try? container.decode(Bool.self, forKey: .estimated)) ?? true
        canAsk = (try? container.decode(Bool.self, forKey: .canAsk)) ?? false
    }
}

extension RecipeNutrition.Values: Decodable {
    private enum CodingKeys: String, CodingKey {
        case kcal, protein, carbs, fat
        case saturated = "saturated_fat"
    }

    /// All of them or none: one that is missing would look like zero.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func number(_ key: CodingKeys) throws -> Double {
            let value = try container.decode(Double.self, forKey: key)
            guard (0...100_000).contains(value) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "No serving has \(value)")
            }
            return value
        }
        (kcal, protein, carbs) = try (number(.kcal), number(.protein), number(.carbs))
        (fat, saturated) = try (number(.fat), number(.saturated))
    }
}

extension RecipeNutrition.Line: Decodable {
    private enum CodingKeys: String, CodingKey {
        case source, estimated, kcal, missing
        case leftInPan = "left_in_pan"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let reason = try? container.decode(String.self, forKey: .missing)
        let value = (try? container.decode(Double.self, forKey: .kcal)).flatMap { (0...100_000).contains($0) ? $0 : nil }
        guard let value, reason == nil else {
            missing = reason.flatMap(RecipeNutrition.Missing.init) ?? .noValue
            return
        }
        kcal = value
        source = (try? container.decode(String.self, forKey: .source)).flatMap(RecipeNutrition.Source.init)
        isEstimated = (try? container.decode(Bool.self, forKey: .estimated)) ?? true
        isLeftInPan = (try? container.decode(Bool.self, forKey: .leftInPan)) ?? false
    }
}

extension KeyedDecodingContainer {
    /// Nil too when it can't be read or doesn't fit, or when the server doesn't have it yet: the recipe and its allergy
    /// warnings still show.
    func nutrition(forKey key: Key, of content: RecipeContent?) -> RecipeNutrition? {
        guard let content, let nutrition = try? decode(RecipeNutrition.self, forKey: key), nutrition.fits(content) else { return nil }
        return nutrition
    }
}

/// What the AI's estimates made of the versions they were asked for.
struct NutritionAnswer: Equatable, Sendable {
    var versions: [RecipeVersion.ID: RecipeNutrition] = [:]
    /// How many foods can still be asked about.
    var left = 0
}

/// "Work out nutrition", from the tap until the numbers are there.
struct NutritionRequest: Equatable, Sendable {
    /// Where it was tapped.
    enum Place: Hashable, Sendable {
        case recipe(RecipeVariant.ID)
        case plan
    }

    enum Status: Equatable, Sendable {
        case running
        case failed(AIFailure)
        /// The AI left some foods out.
        case partly
    }

    /// As many as the server takes.
    static let maxVersions = 30

    /// The same as long as the call is.
    let versions: [RecipeVersion.ID]
    /// Stays the same for "Try again", so estimates whose answer got lost aren't paid for twice.
    var call = AICall()
    var status = Status.running
}

enum NutritionText {
    /// "~1,850 kcal", never on two lines.
    static func calories(_ kcal: Double, isEstimated: Bool) -> String { "\(energy(kcal, isEstimated: isEstimated))\u{a0}kcal" }

    /// "~1,850"
    static func energy(_ kcal: Double, isEstimated: Bool) -> String { (isEstimated && kcal >= 5 ? "~" : "") + number(kcal, to: 10) }

    /// "86 g"
    static func grams(_ grams: Double) -> String { "\(number(grams, to: 1))\u{a0}g" }

    /// To the nearest 10 or 1. What would be zero then, but isn't, is "<10" or "<1".
    static func number(_ value: Double, to step: Double) -> String {
        let rounded = (value / step).rounded() * step
        return rounded == 0 && value > 0 ? "<\(Int(step))" : rounded.formatted(whole)
    }

    /// For VoiceOver: "about 1,850 kilocalories".
    static func spokenCalories(_ kcal: Double, isEstimated: Bool) -> String {
        let text = spoken(kcal, to: 10) { Measurement(value: $0, unit: UnitEnergy.kilocalories).formatted(.measurement(width: .wide, usage: .asProvided, numberFormatStyle: whole)) }
        return isEstimated && kcal >= 5 ? String(localized: "about \(text)") : text
    }

    static func spokenGrams(_ grams: Double) -> String {
        spoken(grams, to: 1) { Measurement(value: $0, unit: UnitMass.grams).formatted(.measurement(width: .wide, usage: .asProvided, numberFormatStyle: whole)) }
    }

    private static let whole = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0))

    private static func spoken(_ value: Double, to step: Double, _ write: (Double) -> String) -> String {
        let rounded = (value / step).rounded() * step
        return rounded == 0 && value > 0 ? String(localized: "less than \(write(step))") : write(rounded)
    }

    /// Under the numbers of a recipe: "not counted: oil, parsley and 2 more". Not "without nuts", which someone with an
    /// allergy could take for a dish that has none. Nil when it is complete.
    static func missing(_ nutrition: RecipeNutrition, in content: RecipeContent, most: Int = 4) -> String? {
        guard nutrition.isIncomplete else { return nil }
        let names = nutrition.notCounted(in: content)
        guard !names.isEmpty else { return someMissing }
        let shown = names.count > most ? names.prefix(most - 1) + [String(localized: "\(names.count - most + 1) more")] : names[...]
        return String(localized: "not counted: \(Array(shown).formatted(.list(type: .and)))")
    }

    static var someMissing: String { String(localized: "some ingredients aren't counted") }

    /// Under an ingredient: where its value comes from, or why it has none.
    static func note(_ line: RecipeNutrition.Line) -> String {
        if let missing = line.missing { return reason(missing) }
        let source: String? = switch line.source {
        case .openFoodFacts: line.isEstimated ? String(localized: "Open Food Facts, partly estimated") : "Open Food Facts"
        case .label: line.isEstimated ? String(localized: "from the label, partly estimated") : String(localized: "from the label")
        case .estimate: String(localized: "estimated")
        case nil: nil
        }
        return [source, line.isLeftInPan ? String(localized: "only a part counts, the rest stays in the pan") : nil]
            .compactMap(\.self).joined(separator: " · ")
    }

    private static func reason(_ missing: RecipeNutrition.Missing) -> String {
        switch missing {
        case .noAmount: String(localized: "not counted: no amount given")
        case .noWeight: String(localized: "not counted: its weight isn't known")
        case .noValue: String(localized: "not counted: no estimate that can be right")
        case .notEstimated: String(localized: "not estimated yet")
        }
    }

    /// The numbers of a serving read out.
    static func spoken(_ values: RecipeNutrition.Values, isEstimated: Bool) -> String {
        [
            spokenCalories(values.kcal, isEstimated: isEstimated), String(localized: "protein: \(spokenGrams(values.protein))"),
            String(localized: "carbs: \(spokenGrams(values.carbs))"), String(localized: "fat: \(spokenGrams(values.fat))"),
        ].joined(separator: ", ")
    }

    /// Said when the asking is over: the same as the card then says.
    static func outcome(of versions: [RecipeVersion]) -> String {
        let numbers = versions.map(\.nutrition)
        guard numbers.contains(where: { $0?.perServing != nil }) else { return cantBeWorkedOut }
        let isIncomplete = numbers.contains { $0?.perServing == nil || $0?.isIncomplete == true }
        let one = versions.count == 1 ? versions.first.flatMap { version in version.nutrition.flatMap { missing($0, in: version.content) } } : nil
        return [String(localized: "Nutrition is worked out"), isIncomplete ? one ?? someMissing : nil].compactMap(\.self).joined(separator: ", ")
    }

    static var cantBeWorkedOut: String { String(localized: "Nutrition can't be worked out") }

    static var partly: String { String(localized: "Merinde couldn't work out every food.") }
}

extension AIFailure {
    /// After "Work out nutrition".
    var explanationOfNutrition: String {
        switch self {
        case .offline: String(localized: "Needs internet. Check your connection and try again.")
        case .interrupted: String(localized: "The connection dropped. Try again: nothing is done twice.")
        case .unavailable: String(localized: "Merinde can't work out nutrition right now. Try again in a moment.")
        case .busy: Self.busyExplanation
        case .unusableAnswer: String(localized: "Merinde couldn't read the estimates it got back.")
        case .refused: String(localized: "Merinde can't work out nutrition here.")
        case .signedOut: String(localized: "Your sign-in or household has changed. Sign out and in again.")
        case .changed: String(localized: "Someone changed this meanwhile. Look at it, then try again.")
        }
    }
}
