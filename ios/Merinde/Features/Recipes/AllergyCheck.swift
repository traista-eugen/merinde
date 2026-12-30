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
    /// `name` is how a stored allergy reads. In English that is the code itself, so tests bring their own.
    init(
        _ checks: [MemberCheck], eaters: Set<UUID>? = nil, in household: HouseholdInfo?, name: (String) -> String = Allergen.shown
    ) {
        let known = household?.people ?? []
        let ids = eaters ?? Set(known.map(\.id)).union(checks.map(\.userID))
        eating = known.filter { ids.contains($0.id) }
        let others = ids.subtracting(known.map(\.id)).sorted { $0.uuidString < $1.uuidString }
        eating += others.map { Person(id: $0, name: String(localized: "Member")) }
        findings = eating.compactMap { person in
            guard let check = checks.first(where: { $0.userID == person.id }) else {
                // Their allergies are newer than the check, so nothing of them was looked at.
                return person.allergies.isEmpty
                    ? nil : Finding(person: person, conflicts: [], unchecked: person.allergies.map(name))
            }
            guard !check.conflicts.isEmpty || !check.unchecked.isEmpty else { return nil }
            return Finding(person: person, conflicts: check.conflicts, unchecked: check.unchecked.map(name))
        }
    }

    /// Everyone else in the household, with or without allergies.
    func notEating(in household: HouseholdInfo?) -> [Person] {
        let ids = Set(eating.map(\.id))
        return (household?.people ?? []).filter { !ids.contains($0.id) }
    }

    /// Those it isn't safe for.
    var warnings: [Finding] { findings.filter { !$0.conflicts.isEmpty } }
    var conflicts: [AllergyConflict] { findings.flatMap(\.conflicts) }
    var unchecked: [(person: Person, allergy: String)] { findings.flatMap { finding in finding.unchecked.map { (finding.person, $0) } } }

    /// Whom to offer "Mihai isn't eating" for. Someone has to be eating.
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

    /// In a few words, for a list of recipes.
    struct Notice: Hashable {
        /// Else nobody could check it.
        let isConflict: Bool
        let text: String
    }

    /// "Mihai: nuts and milk" for each person it isn't safe for, then "check: kiwi (Mihai)" for what nobody could
    /// check. Only without any of them is a recipe safe for everyone who eats.
    var notices: [Notice] {
        warnings.map { Notice(isConflict: true, text: "\($0.person.name): \($0.allergyNames)") }
            + findings.filter { !$0.unchecked.isEmpty }.map { finding in
                let names = finding.unchecked.uniqued().formatted(.list(type: .and))
                return Notice(isConflict: false, text: String(localized: "check: \(names) (\(finding.person.name))"))
            }
    }
}

extension AllergyCheck {
    /// What nobody could check, each once: "kiwi (Mihai)".
    var uncheckedAllergies: [String] { unchecked.map { "\($0.allergy) (\($0.person.name))" }.uniqued() }

    /// "Merinde can't be sure about: kiwi (Mihai). …" Nil when it can.
    var unsure: String? {
        uncheckedAllergies.isEmpty
            ? nil
            : String(localized: "Merinde can't be sure about: \(uncheckedAllergies.formatted(.list(type: .and))). Read the ingredients and the labels.")
    }

    /// What to say before this is planned by hand. Nil when it is safe for everyone who eats.
    var planQuestion: String? {
        let broken = notices.filter(\.isConflict).map(\.text)
        let conflicts = broken.isEmpty ? nil : String(localized: "It breaks an allergy. \(broken.joined(separator: ", "))")
        let lines = [conflicts, unsure].compactMap(\.self)
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// What nobody could check in several dishes.
    struct Unsure: Equatable {
        /// What all or most dishes have is said once, with their names behind a tap.
        struct Common: Hashable {
            /// "kiwi (Mihai)"
            let allergies: String
            let titles: [String]
            let isAll: Bool

            /// "kiwi (Mihai): all 43 dishes"
            var text: String {
                isAll ? String(localized: "\(allergies): all \(titles.count) dishes") : String(localized: "\(allergies): \(titles.count) dishes")
            }
        }

        /// So few names are as short as their number.
        static let fewNames = 3

        var common: [Common] = []
        /// "Soup and Pie: kiwi (Mihai)" for the others. Those with the same allergies share a line.
        var lines: [String] = []
    }

    /// A planned dish. Changed for someone's own meal, a recipe has the same title and is another variant.
    struct Dish {
        let id: RecipeVariant.ID
        let title: String
        let variant: String
        let check: AllergyCheck
    }

    /// Nil when all of them could be checked. Every allergy of everyone who eats is in one of its lines. A dish that comes
    /// twice counts once.
    static func unsure(_ dishes: [Dish]) -> Unsure? {
        let known = dishes.map(\.id).uniqued().map { id in
            let same = dishes.filter { $0.id == id }
            let isAlone = !dishes.contains { $0.title == same[0].title && $0.id != id }
            return (name: isAlone ? same[0].title : "\(same[0].title) (\(same[0].variant))", allergies: same.flatMap(\.check.uncheckedAllergies).uniqued())
        }
        let all = known.flatMap(\.allergies).uniqued()
        let having = Dictionary(uniqueKeysWithValues: all.map { allergy in (allergy, known.indices.filter { known[$0].allergies.contains(allergy) }) })
        let common = all.filter { having[$0]!.count > Unsure.fewNames && having[$0]!.count * 2 > known.count }
        let rest = known.map { (name: $0.name, allergies: $0.allergies.filter { !common.contains($0) }) }.filter { !$0.allergies.isEmpty }
        let unsure = Unsure(
            common: common.map { having[$0]! }.uniqued().map { these in
                Unsure.Common(
                    allergies: common.filter { having[$0] == these }.formatted(.list(type: .and)), titles: these.map { known[$0].name },
                    isAll: these.count == known.count)
            },
            lines: rest.map(\.allergies).uniqued().map { allergies in
                let names = rest.filter { $0.allergies == allergies }.map(\.name)
                return "\(names.formatted(.list(type: .and))): \(allergies.formatted(.list(type: .and)))"
            })
        return unsure == Unsure() ? nil : unsure
    }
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

extension RecipeVersion {
    /// For the whole household, as nobody says who eats an older version.
    func check(in household: HouseholdInfo?) -> AllergyCheck { AllergyCheck(checks, in: household) }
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
