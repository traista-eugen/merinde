import SwiftUI

/// Shown on a recipe that breaks someone's allergy, with the ways forward. The server doesn't save such a
/// recipe; a saved one can still break an allergy that was added later.
struct AllergyCard: View {
    let check: AllergyCheck
    /// A saved recipe gets a variant; one that isn't saved is written again.
    let isSaved: Bool
    let onWithout: ([String]) -> Void
    let onNotEating: (AllergyCheck.Person) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Label(title, systemImage: "exclamationmark.triangle")
                    .font(.headline)
                    .foregroundStyle(Color.beet)
                ForEach(check.warnings) { Text($0.sentence) }
                if !isSaved { Text("This recipe isn't saved.") }
            }
            .font(.subheadline)
            .foregroundStyle(Color.ink)
            .accessibilityElement(children: .combine)

            FlowLayout {
                let list = check.avoid.formatted(.list(type: .and))
                Button(isSaved ? "Variant without \(list)" : "Write it without \(list)") { onWithout(check.avoid) }
                    .buttonStyle(.borderedProminent)
                ForEach(check.canStayAway) { person in
                    Button(person.notEating) { onNotEating(person) }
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
        check.ingredients.isEmpty
            ? String(localized: "A step breaks an allergy")
            : String(localized: "Contains \(check.ingredients.formatted(.list(type: .and)))")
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
    let check: AllergyCheck

    var body: some View {
        let items = check.unchecked.map { "\($0.allergy) (\($0.person.name))" }.uniqued().formatted(.list(type: .and))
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

extension Sequence where Element: Hashable {
    /// The elements without repeats, in their first order.
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
