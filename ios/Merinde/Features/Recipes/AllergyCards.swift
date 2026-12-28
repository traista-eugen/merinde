import SwiftUI

/// Shown on a recipe that breaks someone's allergy, with the ways forward. The backend doesn't save such a
/// recipe; a saved one can still break an allergy that was added later.
struct AllergyCard: View {
    let conflicts: [AllergyConflict]
    let eaters: [Eater]
    /// A saved recipe gets a variant; one that isn't saved is written again.
    let isSaved: Bool
    let onWithout: ([String]) -> Void
    let onNotEating: (Eater) -> Void

    private var ingredients: [String] {
        conflicts.filter { !$0.isInStep }.map(\.ingredient).uniqued()
    }

    /// One line per person: "Mihai is allergic to nuts and milk."
    private var lines: [String] {
        conflicts.map(\.person).uniqued().map { person in
            let allergies = conflicts.filter { $0.person == person }.map(\.allergyName).uniqued()
            return String(localized: "\(person) is allergic to \(allergies.formatted(.list(type: .and))).")
        }
    }

    private var people: [Eater] {
        // Someone has to be eating.
        guard eaters.count > 1 else { return [] }
        return eaters.filter { eater in conflicts.contains { $0.person == eater.name } }
    }

    /// What to leave out: the ingredients, or the allergens when only the steps mention one.
    private var avoid: [String] {
        ingredients.isEmpty ? conflicts.map(\.allergyName).uniqued() : ingredients
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Label(title, systemImage: "exclamationmark.triangle")
                    .font(.headline)
                    .foregroundStyle(Color.beet)
                ForEach(lines, id: \.self) { Text($0) }
                if !isSaved { Text("This recipe isn't saved.") }
            }
            .font(.subheadline)
            .foregroundStyle(Color.ink)
            .accessibilityElement(children: .combine)

            FlowLayout {
                let list = avoid.formatted(.list(type: .and))
                Button(isSaved ? "Variant without \(list)" : "Write it without \(list)") { onWithout(avoid) }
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

/// People with an allergy who aren't counted for this recipe, so a missing warning is explained.
struct NotEatingRow: View {
    let names: [String]
    let onUndo: () -> Void

    var body: some View {
        HStack {
            Label("Not eating: \(names.formatted(.list(type: .and)))", systemImage: "person.slash")
                .foregroundStyle(Color.inkSecondary)
            Spacer(minLength: 12)
            Button("Undo", action: onUndo).fontWeight(.semibold)
        }
        .font(.subheadline)
        .frame(minHeight: 44)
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

/// "Mihai: nuts", one per person, in a list of recipes.
struct AllergyPills: View {
    let warnings: [String]

    var body: some View {
        FlowLayout(spacing: 4) {
            ForEach(warnings, id: \.self) { Pill(text: $0, color: .beet) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Allergy warning: \(warnings.joined(separator: ", "))"))
    }
}

extension AllergyCheck {
    /// "Mihai: nuts and milk" for each person it isn't safe for.
    var summaries: [String] {
        conflicts.map(\.person).uniqued().map { person in
            let allergies = conflicts.filter { $0.person == person }.map(\.allergyName).uniqued()
            return "\(person): \(allergies.formatted(.list(type: .and)))"
        }
    }
}

extension Sequence where Element: Hashable {
    /// The elements without repeats, in their first order.
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
