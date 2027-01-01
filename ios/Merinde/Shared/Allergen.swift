import Foundation

/// The 14 allergens of EU Regulation 1169/2011, by the codes the backend stores
/// ([allergy codes](../../../docs/architecture.md#allergy-codes)).
enum Allergen: String, CaseIterable, Sendable {
    case gluten, crustaceans, eggs, fish, peanuts, soy, milk, nuts, celery, mustard, sesame, sulphites, lupin, molluscs

    /// In lower case, for the middle of a sentence: "allergic to nuts".
    var name: String {
        switch self {
        case .gluten: String(localized: "gluten")
        case .crustaceans: String(localized: "crustaceans")
        case .eggs: String(localized: "eggs")
        case .fish: String(localized: "fish")
        case .peanuts: String(localized: "peanuts")
        case .soy: String(localized: "soy")
        case .milk: String(localized: "milk")
        case .nuts: String(localized: "nuts")
        case .celery: String(localized: "celery")
        case .mustard: String(localized: "mustard")
        case .sesame: String(localized: "sesame")
        case .sulphites: String(localized: "sulphites")
        case .lupin: String(localized: "lupin")
        case .molluscs: String(localized: "molluscs")
        }
    }
}

extension Allergen {
    /// A stored allergy as the person reads it: a code by its name, their own words as they are.
    static func shown(_ allergy: String) -> String { Allergen(rawValue: allergy)?.name ?? allergy }

    /// "Contains peanuts and milk", or nil.
    static func contained(_ allergens: [String]) -> String? {
        guard !allergens.isEmpty else { return nil }
        return String(localized: "Contains \(allergens.map(shown).formatted(.list(type: .and)))")
    }
}

extension AllergyConflict {
    /// What the person is allergic to, in the app's language when it is a known allergen.
    var allergyName: String { allergen.flatMap(Allergen.init)?.name ?? allergy }
}
