import Foundation

/// Checks a saved recipe on the phone against everyone's allergies as they are now: they may have changed
/// since the backend checked it. It uses the allergens the backend stored with each ingredient (the model's
/// tags and its own keywords) and the members' own words. Unlike the backend, it can't tell that a step
/// names an allergen no ingredient has ([allergy check](../../../../docs/architecture.md#ai-features)).
struct AllergyCheck: Equatable {
    struct Person: Equatable, Identifiable {
        let id: UUID
        let name: String
        let allergies: [String]
    }

    var conflicts: [AllergyConflict] = []
    var unchecked: [UncheckedAllergy] = []

    init(conflicts: [AllergyConflict], unchecked: [UncheckedAllergy]) {
        self.conflicts = conflicts
        self.unchecked = unchecked
    }

    init(_ content: RecipeContent, for people: [Person]) {
        for person in people {
            for allergy in person.allergies {
                for part in Self.parts(allergy) {
                    let codes = Allergen.named(part)
                    if codes.isEmpty {
                        matchWords(of: part, person: person.name, in: content)
                        unchecked.append(UncheckedAllergy(person: person.name, allergy: part))
                    } else {
                        for code in codes { matchTag(code, person: person.name, in: content) }
                    }
                }
            }
        }
        conflicts = conflicts.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        unchecked = unchecked.uniqued()
    }

    private mutating func matchTag(_ allergen: Allergen, person: String, in content: RecipeContent) {
        for item in content.ingredients where item.allergens.contains(allergen.rawValue) {
            conflicts.append(
                AllergyConflict(
                    person: person, allergy: allergen.rawValue, allergen: allergen.rawValue, ingredient: item.name, foundBy: ["tag"]))
        }
    }

    /// The member's own words, looked for in ingredient names, and in the steps when no ingredient has them.
    private mutating func matchWords(of allergy: String, person: String, in content: RecipeContent) {
        let terms = allergy.foldedForMatching.split(separator: " ").map(String.init).filter { !Self.grammar.contains($0) }
        func mentions(_ text: String) -> Bool {
            let words = text.foldedForMatching.split(separator: " ")
            return terms.contains { term in words.contains { Self.matches(word: $0, term: term) } }
        }
        let names = content.ingredients.map(\.name).filter(mentions)
        let places = names.isEmpty ? content.steps.filter(mentions) : names
        conflicts += places.map {
            AllergyConflict(person: person, allergy: allergy, allergen: nil, ingredient: $0, foundBy: [names.isEmpty ? "step" : "keyword"])
        }
    }

    /// "căpșuni" finds "căpșunile" and "căpșună"; short words match only as they are. Rather a false warning than a miss.
    private static func matches(word: Substring, term: String) -> Bool {
        guard term.count >= 4 else { return word == term }
        if word.hasPrefix(term) { return true }
        var stem = Substring(term)
        if let last = stem.last, "aeious".contains(last) { stem.removeLast() }
        return stem.count >= 4 && word.hasPrefix(stem)
    }

    /// "kiwi și nuci" is two allergies.
    private static func parts(_ allergy: String) -> [String] {
        let words = allergy.components(separatedBy: CharacterSet(charactersIn: ",;/+&()\n.")).flatMap { piece in
            piece.split(whereSeparator: \.isWhitespace)
                .split { ["si", "sau", "and", "or"].contains(String($0).foldedForMatching) }
                .map { $0.joined(separator: " ") }
        }
        let named = words.filter { !$0.foldedForMatching.isEmpty }
        // Never lose an allergy: one written in signs only is still shown.
        return named.isEmpty ? [allergy] : named
    }

    private static let grammar: Set<String> = [
        "a", "al", "cu", "de", "din", "la", "pe", "in", "un", "o", "an", "to", "of", "for", "from", "with", "the", "on",
        "alergie", "alergic", "alergica", "intoleranta", "allergy", "allergic", "intolerance", "intolerant",
    ]
}

extension HouseholdInfo {
    /// Everyone, with the names the backend's check uses: someone without a name is "Member n" by their place.
    var people: [AllergyCheck.Person] {
        members.enumerated().map { index, member in
            let name = member.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return AllergyCheck.Person(
                id: member.userID, name: name.isEmpty ? String(localized: "Member \(index + 1)") : name,
                allergies: member.needs.allergies)
        }
    }
}
