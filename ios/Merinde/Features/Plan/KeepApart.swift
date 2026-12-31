import SwiftUI

/// Food on the table that someone who eats something else has an allergy to
/// ([rules](../../../../docs/portions.md#6-separate-food-for-some-of-you)).
struct KeepApart: Codable, Hashable {
    let meal: PlannedMeal.ID
    /// "The dish for Ioana", or "The shared dish".
    let dish: String
    let person: String
    /// The one holding the phone, who has no name yet.
    let isYou: Bool
    /// Else nobody could check it.
    let isConflict: Bool
    /// "nuts and milk". Empty when the dish's recipe isn't here, so that nothing of it could be checked.
    let allergies: String

    /// Everyone at the table against each dish they don't eat. Nothing for a meal of one dish.
    /// `checks` are those of a dish's recipe now, nil when it isn't here.
    static func all(_ table: MealTable, in household: HouseholdInfo?, checks: (PlannedMeal) -> [MemberCheck]?) -> [KeepApart] {
        guard table.seats.count > 1 else { return [] }
        return table.seats.flatMap { seat -> [KeepApart] in
            let checks = checks(seat.dish)
            // Before the household is known, those the server names.
            let everyone = table.members.isEmpty ? table.people.union((checks ?? []).map(\.userID)) : table.people
            let others = table.seats.filter { $0 != seat }.reduce(into: Set()) { $0.formUnion($1.eaters ?? []) }
            let eaters = seat.eaters ?? everyone.subtracting(others)
            let name = seat.dish.isShared ? String(localized: "The shared dish") : String(localized: "The dish for \(PlanText.names(eaters, in: household))")
            guard let checks else {
                // Someone this phone doesn't know yet may have an allergy.
                let safe = Set((household?.people ?? []).filter(\.allergies.isEmpty).map(\.id))
                return everyone.subtracting(eaters).isSubset(of: safe)
                    ? [] : [KeepApart(meal: seat.dish.id, dish: name, person: "", isYou: false, isConflict: false, allergies: "")]
            }
            return AllergyCheck(checks, eaters: everyone.subtracting(eaters), in: household).findings.flatMap { finding in
                let unsure = finding.unchecked.uniqued().formatted(.list(type: .and))
                return [(true, finding.allergyNames), (false, unsure)].filter { !$1.isEmpty }.map {
                    KeepApart(meal: seat.dish.id, dish: name, person: finding.person.name, isYou: finding.person.isYou, isConflict: $0, allergies: $1)
                }
            }
        }
    }

    /// "The dish for Ioana has nuts, and Mihai is allergic."
    var sentence: String {
        if allergies.isEmpty { return "\(unknown)." }
        return switch (isConflict, isYou) {
        case (true, false): String(localized: "\(dish) has \(allergies), and \(person) is allergic.")
        case (true, true): String(localized: "\(dish) has \(allergies), and you're allergic.")
        case (false, false): String(localized: "\(dish) may contain \(allergies), and \(person) is allergic.")
        case (false, true): String(localized: "\(dish) may contain \(allergies), and you're allergic.")
        }
    }

    private var unknown: String { String(localized: "\(dish) can't be checked") }

    /// In a few words, for the plan.
    var notice: AllergyCheck.Notice {
        allergies.isEmpty ? AllergyCheck.Notice(isConflict: false, text: unknown) : AllergyCheck.Notice(isConflict: isConflict, text: isConflict
            ? String(localized: "keep apart: \(allergies) (\(person))") : String(localized: "maybe keep apart: \(allergies) (\(person))"))
    }
}

extension PlanModel {
    func keepApart(at place: MealPlace, _ recipes: RecipesModel, in household: HouseholdInfo?) -> [KeepApart] {
        table(at: place).map { table in
            // Those that are still being read aren't missing.
            KeepApart.all(table, in: household) { dish in
                dish.variantID.flatMap(recipes.variant)?.current.checks ?? (recipes.state == .loading ? [] : nil)
            }
        } ?? []
    }
}

extension MealTable {
    /// What to ask before someone's own dish goes, cooked or not: they get the shared one then, unless that is cooked.
    @MainActor
    func questionBeforeRemoving(_ dish: PlannedMeal, _ recipes: RecipesModel, in household: HouseholdInfo?) -> String? {
        guard let shared, !shared.isCooked, shared.id != dish.id else { return nil }
        return recipes.planQuestion(shared.variantID, for: eaters(of: dish.id), in: household)
    }
}

/// "Keep them apart" and "Check", for a meal with separate food.
struct KeepApartCards: View {
    let all: [KeepApart]

    var body: some View {
        let sure = all.filter(\.isConflict), unsure = all.filter { !$0.isConflict }
        if !sure.isEmpty {
            card(sure, .beet, String(localized: "Keep them apart"), String(localized: "Use other spoons and another board."))
        }
        if !unsure.isEmpty {
            let allergies = unsure.map(\.allergies).filter { !$0.isEmpty }.uniqued()
            card(
                unsure, .saffron,
                allergies.isEmpty ? String(localized: "Check this yourself") : String(localized: "Check: may contain \(allergies.formatted(.list(type: .and)))"),
                String(localized: "Read the labels. When in doubt, use other spoons and another board."))
        }
    }

    private func card(_ found: [KeepApart], _ color: Color, _ title: String, _ advice: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: "exclamationmark.triangle").font(.headline).foregroundStyle(color)
            Group {
                ForEach(found, id: \.self) { Text(verbatim: $0.sentence) }
                Text(verbatim: advice)
            }
            .font(.subheadline)
            .foregroundStyle(Color.ink)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.11), in: shape)
        .background(Color.card, in: shape)
        .accessibilityElement(children: .combine)
    }
}
