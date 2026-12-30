import SwiftUI

/// Shown on a recipe that breaks someone's allergy, with the ways forward. The server doesn't save such a
/// recipe; a saved one can still break an allergy that was added later.
struct AllergyCard: View {
    let check: AllergyCheck
    /// A saved recipe gets a variant; one that isn't saved is written again.
    let isSaved: Bool
    /// Without these it only warns.
    var onWithout: (([String]) -> Void)?
    var onNotEating: ((AllergyCheck.Person) -> Void)?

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

            if let onWithout, let onNotEating {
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
            let list = names.formatted(.list(type: .and))
            Label("Not eating: \(list)", systemImage: "person.slash")
                .foregroundStyle(Color.inkSecondary)
            Spacer(minLength: 12)
            Button("Undo", action: onUndo).fontWeight(.semibold)
        }
        .font(.subheadline)
        .frame(minHeight: 44)
    }
}

/// Allergies the check can't cover, or can't be sure of after an edit. They are always shown, never treated as passed.
struct UncheckedAllergyCard: View {
    let text: String
    /// On the plan: which allergies, in which dishes.
    var dishes = AllergyCheck.Unsure()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Label("Check this yourself", systemImage: "exclamationmark.triangle")
                    .font(.headline)
                    .foregroundStyle(Color.saffron)
                Group {
                    Text(verbatim: text)
                    ForEach(dishes.common, id: \.self) { Text(verbatim: $0.text).fontWeight(.semibold) }
                    ForEach(dishes.lines, id: \.self) { Text(verbatim: $0) }
                }
                .font(.subheadline)
                .foregroundStyle(Color.ink)
            }
            .accessibilityElement(children: .combine)
            // By what stays the same while a plan grows, so an open list stays open.
            ForEach(dishes.common, id: \.allergies) { DishNames(dishes: $0, isOnly: dishes.common.count == 1) }
        }
        .modifier(CautionCard())
    }
}

/// The names of many dishes, behind a tap.
private struct DishNames: View {
    let dishes: AllergyCheck.Unsure.Common
    /// Else the button says for which allergy.
    let isOnly: Bool
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { isOpen.toggle() } label: {
                HStack(spacing: 5) {
                    Text(isOnly ? String(localized: "Which dishes") : String(localized: "Which dishes: \(dishes.allergies)"))
                        .multilineTextAlignment(.leading)
                    Image(systemName: isOpen ? "chevron.up" : "chevron.down").imageScale(.small)
                }
                .fontWeight(.semibold)
                .foregroundStyle(Color.accentColor)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? Text("Expanded") : Text("Collapsed"))
            if isOpen { Text(verbatim: dishes.titles.formatted(.list(type: .and))).foregroundStyle(Color.ink) }
        }
        .font(.subheadline)
    }
}

/// On what the server couldn't check again: a new allergy may be missing. Shows nothing while all is well.
struct OutdatedAllergiesCard: View {
    @Environment(RecipesModel.self) private var recipes
    @State private var isLoading = false

    /// For a recipe that isn't saved, whose check is older than someone's allergies. Only writing it again checks it.
    var isDraftOutdated = false

    var body: some View {
        if isDraftOutdated {
            VStack(alignment: .leading, spacing: 4) {
                Label("Allergy warnings may be out of date", systemImage: "exclamationmark.triangle")
                    .font(.headline)
                    .foregroundStyle(Color.saffron)
                Text("Someone's allergies have changed since this was written. It is checked again when you have it rewritten.")
                    .font(.subheadline)
                    .foregroundStyle(Color.ink)
            }
            .accessibilityElement(children: .combine)
            .modifier(CautionCard())
        } else if recipes.mayBeOutdated {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Allergy warnings may be out of date", systemImage: "exclamationmark.triangle")
                        .font(.headline)
                        .foregroundStyle(Color.saffron)
                    Text("Your recipes couldn't be checked again. If someone just added an allergy, it may be missing here.")
                        .font(.subheadline)
                        .foregroundStyle(Color.ink)
                }
                .accessibilityElement(children: .combine)
                Button("Try again") {
                    Task {
                        isLoading = true
                        await recipes.load()
                        isLoading = false
                    }
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: 17))
                .font(.subheadline.weight(.semibold))
                .disabled(isLoading)
            }
            .modifier(CautionCard())
        }
    }
}

private struct CautionCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.saffron.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// "Mihai: nuts" and "check: kiwi (Mihai)", in a list of recipes.
struct AllergyPills: View {
    let notices: [AllergyCheck.Notice]

    var body: some View {
        FlowLayout(spacing: 4) {
            ForEach(notices, id: \.self) { Pill(text: $0.text, color: $0.isConflict ? .beet : .saffron) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Allergy warning: \(notices.map(\.text).joined(separator: ", "))"))
    }
}

/// What a list says about a recipe: whether the pantry has it all, but only when it is safe for everyone who eats.
struct RecipePill: View {
    let check: AllergyCheck
    /// Nil until the pantry is loaded.
    let stock: RecipeStock?

    var body: some View {
        if !check.notices.isEmpty {
            AllergyPills(notices: check.notices)
        } else if let stock {
            StockPill(stock: stock)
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
