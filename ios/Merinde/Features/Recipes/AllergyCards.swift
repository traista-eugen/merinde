import SwiftUI

/// Shown on a recipe that breaks someone's allergy. The backend checks this in code and doesn't save
/// such a recipe, so the card offers the two ways forward.
struct AllergyCard: View {
    let result: GeneratedRecipe
    let onWithout: ([String]) -> Void
    let onNotEating: (Eater) -> Void

    private var ingredients: [String] {
        result.conflicts.filter { !$0.isInStep }.map(\.ingredient).uniqued()
    }

    /// One line per person: "Mihai is allergic to nuts and milk."
    private var lines: [String] {
        result.conflicts.map(\.person).uniqued().map { person in
            let allergies = result.conflicts.filter { $0.person == person }.map(\.allergyName).uniqued()
            return String(localized: "\(person) is allergic to \(allergies.formatted(.list(type: .and))).")
        }
    }

    private var people: [Eater] {
        // Someone has to be eating.
        guard result.eaters.count > 1 else { return [] }
        return result.eaters.filter { eater in result.conflicts.contains { $0.person == eater.name } }
    }

    /// What to leave out: the ingredients, or the allergens when only the steps mention one.
    private var avoid: [String] {
        ingredients.isEmpty ? result.conflicts.map(\.allergyName).uniqued() : ingredients
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Label(title, systemImage: "exclamationmark.triangle")
                    .font(.headline)
                    .foregroundStyle(Color.beet)
                ForEach(lines, id: \.self) { Text($0) }
                Text("This recipe isn't saved.")
            }
            .font(.subheadline)
            .foregroundStyle(Color.ink)
            .accessibilityElement(children: .combine)

            FlowLayout {
                Button("Write it without \(avoid.formatted(.list(type: .and)))") { onWithout(avoid) }
                    .buttonStyle(.borderedProminent)
                ForEach(people) { person in
                    Button("\(person.name) isn't eating") { onNotEating(person) }
                        .buttonStyle(.bordered)
                }
            }
            .buttonBorderShape(.roundedRectangle(radius: 17))
            .font(.subheadline.weight(.semibold))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.beet.opacity(0.13), in: shape)
        .background(Color.card, in: shape)
        .overlay(shape.strokeBorder(Color.beet.opacity(0.45), lineWidth: 1.5))
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 16, style: .continuous) }

    private var title: String {
        ingredients.isEmpty
            ? String(localized: "A step breaks an allergy")
            : String(localized: "Contains \(ingredients.formatted(.list(type: .and)))")
    }
}

/// Allergies the check can't cover. They are always shown, never treated as passed.
struct UncheckedAllergyCard: View {
    let unchecked: [UncheckedAllergy]

    var body: some View {
        let items = unchecked.uniqued().map { "\($0.allergy) (\($0.person))" }.formatted(.list(type: .and))
        VStack(alignment: .leading, spacing: 4) {
            Label("Check this yourself", systemImage: "exclamationmark.triangle")
                .font(.headline)
                .foregroundStyle(Color.saffron)
            Text("Merinde can't fully check recipes for: \(items). Read the ingredients and the labels.")
                .font(.subheadline)
                .foregroundStyle(Color.ink)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.saffron.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

extension Sequence where Element: Hashable {
    /// The elements without repeats, in their first order.
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
