import Foundation

/// What the server found in a recipe for one member with allergies, against their allergies when it was asked.
/// The rules are only there ([allergies](../../../../docs/api.md#allergies)).
struct MemberCheck: Codable, Equatable, Sendable {
    let userID: UUID
    var conflicts: [AllergyConflict] = []
    /// Allergies the cook must check, as the member wrote them: those no list of words covers, and those an edit
    /// left unsure. They must be shown, never treated as passed.
    var unchecked: [String] = []

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case conflicts, unchecked
    }
}

struct AllergyConflict: Codable, Equatable, Sendable {
    /// As the member wrote it.
    let allergy: String
    /// The EU allergen behind it; nil for a word of the member's own.
    let allergen: String?
    /// Its place in the recipe's ingredients, or in the steps when only a step mentions it.
    let ingredient: Int?
    let step: Int?
    /// The ingredient's name, or the step.
    let text: String
}

/// The same for the people who eat, with their names, ready to show.
struct AllergyCheck: Equatable {
    struct Person: Equatable, Identifiable, Sendable {
        let id: UUID
        let name: String
        /// The person holding the phone, who has no name yet: the app says "you" to them.
        var isYou = false
        var allergies: [String] = []
    }

    struct Finding: Equatable, Identifiable {
        let person: Person
        let conflicts: [AllergyConflict]
        let unchecked: [String]

        var id: UUID { person.id }
        /// "nuts and milk"
        var allergyNames: String { conflicts.map(\.allergyName).uniqued().formatted(.list(type: .and)) }
    }

    /// Everyone it was made for.
    private(set) var eating: [Person] = []
    /// Only those with something to say.
    private(set) var findings: [Finding] = []

    init() {}

    /// `eaters` is nil for everyone. Nobody is left out for being unknown to this phone: they may have joined just now.
    init(_ checks: [MemberCheck], eaters: Set<UUID>? = nil, in household: HouseholdInfo?) {
        let known = household?.people ?? []
        let ids = eaters ?? Set(known.map(\.id)).union(checks.map(\.userID))
        eating = known.filter { ids.contains($0.id) }
        let others = ids.subtracting(known.map(\.id)).sorted { $0.uuidString < $1.uuidString }
        eating += others.map { Person(id: $0, name: String(localized: "Member")) }
        findings = eating.compactMap { person in
            guard let check = checks.first(where: { $0.userID == person.id }) else {
                // Their allergies are newer than the check, so nothing of them was looked at.
                return person.allergies.isEmpty
                    ? nil : Finding(person: person, conflicts: [], unchecked: person.allergies.map(Allergen.shown))
            }
            guard !check.conflicts.isEmpty || !check.unchecked.isEmpty else { return nil }
            return Finding(person: person, conflicts: check.conflicts, unchecked: check.unchecked.map(Allergen.shown))
        }
    }

    /// Those it isn't safe for.
    var warnings: [Finding] { findings.filter { !$0.conflicts.isEmpty } }
    var conflicts: [AllergyConflict] { findings.flatMap(\.conflicts) }
    var unchecked: [(person: Person, allergy: String)] { findings.flatMap { finding in finding.unchecked.map { (finding.person, $0) } } }

    /// For "Mihai isn't eating".
    func eaters(without person: Person) -> Set<UUID> { Set(eating.map(\.id)).subtracting([person.id]) }
    /// Whom to offer it for. Someone has to be eating.
    var canStayAway: [Person] { eating.count > 1 ? warnings.map(\.person) : [] }

    /// The ingredients it isn't safe for someone with.
    var ingredients: [String] { conflicts.filter { $0.step == nil }.map(\.text).uniqued() }
    /// What to leave out: the ingredients, or the allergens when only the steps mention one.
    var avoid: [String] { ingredients.isEmpty ? conflicts.map(\.allergyName).uniqued() : ingredients }

    /// For the row of an ingredient or a step: "Mihai: allergic to nuts".
    func notes(ingredient: Int? = nil, step: Int? = nil) -> [String] {
        findings.flatMap { finding in
            finding.conflicts.filter { $0.ingredient == ingredient && $0.step == step }.map(\.allergyName).uniqued().map { name in
                finding.person.isYou
                    ? String(localized: "You are allergic to \(name)") : String(localized: "\(finding.person.name): allergic to \(name)")
            }
        }
    }

    /// "Mihai: nuts and milk" for each person it isn't safe for.
    var summaries: [String] { warnings.map { "\($0.person.name): \($0.allergyNames)" } }
}

extension Sequence<AllergyCheck> {
    /// What nobody could check, each once: "kiwi (Mihai)".
    var uncheckedAllergies: [String] { flatMap(\.unchecked).map { "\($0.allergy) (\($0.person.name))" }.uniqued() }
}

extension AllergyCheck.Finding {
    /// "Mihai is allergic to nuts and milk."
    var sentence: String {
        person.isYou
            ? String(localized: "You are allergic to \(allergyNames).") : String(localized: "\(person.name) is allergic to \(allergyNames).")
    }
}

extension AllergyCheck.Person {
    /// The button that leaves them out.
    var notEating: String { isYou ? String(localized: "I'm not eating") : String(localized: "\(name) isn't eating") }
}

extension HouseholdInfo {
    /// Everyone. Someone without a name is "Member n" by their place, or "You".
    var people: [AllergyCheck.Person] {
        members.enumerated().map { index, member in
            let name = member.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isYou = name.isEmpty && member.userID == currentUserID
            return AllergyCheck.Person(
                id: member.userID, name: !name.isEmpty ? name : isYou ? String(localized: "You") : String(localized: "Member \(index + 1)"),
                isYou: isYou, allergies: member.needs.allergies)
        }
    }
}
