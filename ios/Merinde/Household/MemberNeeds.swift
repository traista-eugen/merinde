import Foundation

/// What a member doesn't eat, as stored on `member`: diets in English, allergies as EU codes or the
/// member's own words ([codes](../../../docs/architecture.md#allergy-codes)). Values the app doesn't
/// know are kept and shown as they are, never dropped.
struct MemberNeeds: Equatable, Codable, Sendable {
    /// The server's limits, in Unicode scalars and entries.
    static let maxAllergyLength = 200
    static let maxAllergies = 50

    var diets: [String] = []
    var allergies: [String] = []

    var isEmpty: Bool { diets.isEmpty && allergies.isEmpty }

    func has(_ diet: Diet) -> Bool { diets.contains(diet.rawValue) }
    func has(_ chip: AllergyChip) -> Bool { chip.codes.allSatisfy { allergies.contains($0.rawValue) } }

    /// Stored diets without a chip of their own.
    var otherDiets: [String] { diets.filter { Diet(rawValue: $0) == nil } }

    /// Stored allergies that no chip shows: the member's own words, and codes without a chip.
    var otherAllergies: [String] {
        let shown = Set(AllergyChip.allCases.filter(has).flatMap(\.codes).map(\.rawValue))
        return allergies.filter { !shown.contains($0) }
    }

    mutating func toggle(_ diet: Diet) {
        if has(diet) { diets.removeAll { $0 == diet.rawValue } } else { diets.append(diet.rawValue) }
    }

    mutating func toggle(_ chip: AllergyChip) {
        let codes = chip.codes.map(\.rawValue)
        let isOn = has(chip)
        allergies.removeAll(where: codes.contains)
        if !isOn { allergies += codes }
    }

    /// Adds what was typed under "Other". A name the app knows ("nuts", "lapte") is stored as its code,
    /// which the check covers fully; the parts of a list are stored one by one. False, and nothing changed,
    /// when it doesn't fit: an allergy is never cut.
    mutating func addAllergy(_ text: String) -> Bool {
        var added = allergies
        for part in Self.parts(of: text) {
            let new = Allergen.named(part).map(\.rawValue)
            for value in new.isEmpty ? [part] : new where !added.contains(where: { $0.isSameAllergy(as: value) }) {
                guard value.unicodeScalars.count <= Self.maxAllergyLength else { return false }
                added.append(value)
            }
        }
        guard added.count <= Self.maxAllergies else { return false }
        allergies = added
        return true
    }

    /// "kiwi, nuts (all kinds, also oil)" is two. Words such as "and" stay: the server looks at the parts itself.
    private static func parts(of text: String) -> [String] {
        var parts = [""], depth = 0
        for character in text {
            if character == "(" { depth += 1 }
            if character == ")" { depth = max(0, depth - 1) }
            if character.isNewline || ",;".contains(character), depth == 0 { parts.append("") } else { parts[parts.count - 1].append(character) }
        }
        return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// "Vegetarian, no pork", or nil.
    var dietSummary: String? {
        diets.isEmpty ? nil : diets.map { Diet(rawValue: $0)?.title ?? $0 }.formatted(.list(type: .and))
    }

    /// "Allergic to nuts and milk", or nil.
    var allergySummary: String? {
        guard !allergies.isEmpty else { return nil }
        let names = allergies.map { Allergen(rawValue: $0)?.name ?? $0 }
        return String(localized: "Allergic to \(names.formatted(.list(type: .and)))")
    }
}

/// The diets with a chip. The raw values go into the AI prompt as they are.
enum Diet: String, CaseIterable, Identifiable, Sendable {
    case vegetarian, vegan, pescatarian
    case noPork = "no pork"
    case halal
    case lowSalt = "low salt"
    case lowSaturatedFat = "low saturated fat"
    case lowGlycemicIndex = "low glycemic index"

    var id: Self { self }

    var title: String {
        switch self {
        case .vegetarian: String(localized: "Vegetarian")
        case .vegan: String(localized: "Vegan")
        case .pescatarian: String(localized: "Pescatarian")
        case .noPork: String(localized: "No pork")
        case .halal: String(localized: "Halal")
        case .lowSalt: String(localized: "Low salt")
        case .lowSaturatedFat: String(localized: "Low saturated fat")
        case .lowGlycemicIndex: String(localized: "Low glycemic index")
        }
    }

    /// A matter of how much, which the AI can only aim for. The page says so.
    var isGuidance: Bool {
        switch self {
        case .lowSalt, .lowSaturatedFat, .lowGlycemicIndex: true
        case .vegetarian, .vegan, .pescatarian, .noPork, .halal: false
        }
    }
}

/// The allergies with a chip, and the EU codes each stands for.
enum AllergyChip: CaseIterable, Identifiable, Sendable {
    case nuts, peanuts, gluten, lactose, eggs, fish, shellfish, soy, sesame, celery, mustard

    var id: Self { self }

    var codes: [Allergen] {
        switch self {
        case .nuts: [.nuts]
        case .peanuts: [.peanuts]
        case .gluten: [.gluten]
        case .lactose: [.milk]
        case .eggs: [.eggs]
        case .fish: [.fish]
        case .shellfish: [.crustaceans, .molluscs]
        case .soy: [.soy]
        case .sesame: [.sesame]
        case .celery: [.celery]
        case .mustard: [.mustard]
        }
    }

    var title: String {
        switch self {
        case .nuts: String(localized: "Nuts")
        case .peanuts: String(localized: "Peanuts")
        case .gluten: String(localized: "Gluten")
        case .lactose: String(localized: "Lactose")
        case .eggs: String(localized: "Eggs")
        case .fish: String(localized: "Fish")
        case .shellfish: String(localized: "Shellfish")
        case .soy: String(localized: "Soy")
        case .sesame: String(localized: "Sesame")
        case .celery: String(localized: "Celery")
        case .mustard: String(localized: "Mustard")
        }
    }
}

extension Allergen {
    /// The allergens a text is exactly the name of: a code, a chip's title, or the name in the app's language.
    /// Empty for anything else, which then counts as the member's own words.
    static func named(_ text: String) -> [Allergen] {
        let text = text.foldedForMatching
        if let chip = AllergyChip.allCases.first(where: { $0.title.foldedForMatching == text }) { return chip.codes }
        return allCases.filter { $0.rawValue == text || $0.name.foldedForMatching == text }
    }
}

extension String {
    /// What has no letters at all, such as an emoji, is compared as it is.
    func isSameAllergy(as other: String) -> Bool {
        let folded = foldedForMatching
        return folded.isEmpty ? self == other : folded == other.foldedForMatching
    }

    /// Lower case, without diacritics or punctuation, words one space apart.
    var foldedForMatching: String {
        folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en"))
            .split { !$0.isLetter && !$0.isNumber }
            .joined(separator: " ")
    }
}
