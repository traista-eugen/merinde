import SwiftUI

/// Food on the table that someone who eats something else has an allergy to
/// ([rules](../../../../docs/portions.md#6-separate-food-for-some-of-you)).
struct KeepApart: Hashable {
    let meal: PlannedMeal.ID
    /// "The dish for Ioana", or "The shared dish".
    let dish: String
    let person: String
    /// The one holding the phone, who has no name yet.
    let isYou: Bool
    /// Else nobody could check it.
    let isConflict: Bool
    /// "nuts and milk"
    let allergies: String

    /// Everyone at the table against each dish they don't eat. Nothing for a meal of one dish.
    /// `checks` are those of a dish's recipe now, nil when it isn't here.
    static func all(_ table: MealTable, in household: HouseholdInfo?, checks: (PlannedMeal) -> [MemberCheck]?) -> [KeepApart] {
        guard table.seats.count > 1 else { return [] }
        return table.seats.flatMap { seat -> [KeepApart] in
            guard let checks = checks(seat.dish) else { return [] }
            // Before the household is known, those the server names.
            let everyone = table.members.isEmpty ? table.people.union(checks.map(\.userID)) : table.people
            let others = table.seats.filter { $0 != seat }.reduce(into: Set()) { $0.formUnion($1.eaters ?? []) }
            let eaters = seat.eaters ?? everyone.subtracting(others)
            let name = seat.dish.isShared ? String(localized: "The shared dish") : String(localized: "The dish for \(PlanText.names(eaters, in: household))")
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
        switch (isConflict, isYou) {
        case (true, false): String(localized: "\(dish) has \(allergies), and \(person) is allergic.")
        case (true, true): String(localized: "\(dish) has \(allergies), and you're allergic.")
        case (false, false): String(localized: "\(dish) may contain \(allergies), and \(person) is allergic.")
        case (false, true): String(localized: "\(dish) may contain \(allergies), and you're allergic.")
        }
    }

    /// In a few words, for the plan.
    var notice: AllergyCheck.Notice {
        AllergyCheck.Notice(isConflict: isConflict, text: isConflict
            ? String(localized: "keep apart: \(allergies) (\(person))") : String(localized: "maybe keep apart: \(allergies) (\(person))"))
    }
}

extension PlanModel {
    func keepApart(at place: MealPlace, _ recipes: RecipesModel, in household: HouseholdInfo?) -> [KeepApart] {
        table(at: place).map { table in
            KeepApart.all(table, in: household) { dish in dish.variantID.flatMap(recipes.variant)?.current.checks }
        } ?? []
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
            card(
                unsure, .saffron, String(localized: "Check: may contain \(unsure.map(\.allergies).uniqued().formatted(.list(type: .and)))"),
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
