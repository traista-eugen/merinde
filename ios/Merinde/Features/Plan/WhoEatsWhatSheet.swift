import SwiftUI

/// Everyone at a meal with what they have, to give someone something else
/// ([Separate food](../../../../docs/design/pantry-plan-list.md#separate-food)).
struct WhoEatsWhatSheet: View {
    @Environment(PlanModel.self) private var plan
    @Environment(RecipesModel.self) private var recipes
    @Environment(HouseholdModel.self) private var household
    @Environment(Connectivity.self) private var connectivity
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    let place: MealPlace

    @State private var changing: Person?

    private struct Person: Identifiable { let id: UUID }

    var body: some View {
        let table = plan.table(at: place)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SheetHeader(title: String(localized: "Who eats what"), subtitle: place.title) { dismiss() }
                OutdatedAllergiesCard()
                if let table {
                    VStack(spacing: 0) {
                        ForEach(household.household?.members ?? []) { member in
                            if member.id != household.household?.members.first?.id { Divider().padding(.leading, 60) }
                            row(member, table)
                        }
                    }
                    .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    KeepApartCards(all: plan.keepApart(at: place, recipes, in: household.household))
                    Text("Tap a person to give them other food, or to say they're not eating at home. Whoever joins the household later gets the shared dish.")
                        .font(.footnote)
                        .foregroundStyle(Color.inkSecondary)
                } else {
                    Text("This meal isn't in the plan any more.").foregroundStyle(Color.inkSecondary)
                }
            }
            .padding(20)
        }
        .background(Color.paper)
        .safeAreaInset(edge: .bottom) {
            Button { dismiss() } label: { Text("Done").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(16)
                .background(Color.paper)
        }
        // Half a screen would hide the warning below the people.
        .presentationDetents([.large])
        .sheet(item: $changing) { person in
            // What someone else changed shows in the plan, with a message over it.
            SomethingElseSheet(place: place, person: person.id) { if $0 == .notAll { dismiss() } }
        }
        .task { await plan.load() }
        .task { await recipes.load() }
    }

    private func row(_ member: HouseholdMember, _ table: MealTable) -> some View {
        let dish = table.dish(of: member.userID), canChange = table.canChange(member.userID)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        return Button { changing = Person(id: member.userID) } label: {
            layout {
                InitialsCircle(initials: member.initials, size: 36, foreground: .white, background: .accentColor).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: household.household?.shownName(of: member) ?? "").font(.body.weight(.semibold)).foregroundStyle(Color.ink)
                    Text(verbatim: food(dish, table, member)).foregroundStyle(Color.inkSecondary)
                    NeedsLines(needs: member.needs)
                    let notices = dish.map { recipes.check($0, for: [member.userID], in: household.household).notices } ?? []
                    if !notices.isEmpty { AllergyPills(notices: notices).padding(.top, 4) }
                }
                .font(.subheadline)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                if canChange, !typeSize.isAccessibilitySize {
                    Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(Color.inkSecondary).accessibilityHidden(true)
                } else if !canChange {
                    Pill(text: String(localized: "Cooked"), color: .herb)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canChange || plan.isPlanning || !connectivity.isOnline)
        .accessibilityElement(children: .combine)
    }

    private func food(_ dish: PlannedMeal?, _ table: MealTable, _ member: HouseholdMember) -> String {
        if let dish { return recipes.title(of: dish) }
        return table.leftOut.contains(member.userID) ? String(localized: "Not eating at home") : String(localized: "Nothing: it was cooked before they joined")
    }
}

/// Someone's allergies, and their diet.
struct NeedsLines: View {
    let needs: MemberNeeds

    var body: some View {
        if !needs.allergies.isEmpty {
            Text("Allergy: \(needs.allergies.map(Allergen.shown).formatted(.list(type: .and)))")
                .font(.footnote.weight(.semibold)).foregroundStyle(Color.beet)
        }
        if let diet = needs.dietSummary { Text(verbatim: diet).font(.footnote).foregroundStyle(Color.inkSecondary) }
    }
}

/// A sheet's title with what it is about, and ×.
struct SheetHeader: View {
    let title: String
    let subtitle: String
    var initials: String?
    let onClose: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            // A very large title needs the width.
            if let initials, !typeSize.isAccessibilitySize {
                InitialsCircle(initials: initials, size: 40, foreground: .white, background: .accentColor).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).font(.title2.bold()).fontDesign(.serif).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
                Text(verbatim: subtitle).font(.subheadline).foregroundStyle(Color.inkSecondary)
            }
            Spacer(minLength: 0)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.footnote.bold())
                    .foregroundStyle(Color.inkSecondary)
                    .frame(width: 30, height: 30)
                    .background(Color.fill, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
            .accessibilityLabel("Close")
        }
    }
}

extension RecipesModel {
    func variant(_ id: RecipeVariant.ID) -> RecipeVariant? { recipe(ofVariant: id)?.variants.first { $0.id == id } }

    /// A planned dish for some of those who eat it. Without its recipe here, nobody has checked it for their allergies.
    func check(_ dish: PlannedMeal, for people: Set<UUID>, in household: HouseholdInfo?) -> AllergyCheck {
        AllergyCheck(dish.variantID.flatMap(variant)?.current.checks ?? [], eaters: people, in: household)
    }

    /// What to ask before they get this. Without its recipe here, or when that was deleted (nil), nobody can say that it's
    /// safe.
    func planQuestion(_ id: RecipeVariant.ID?, for eaters: Set<UUID>?, in household: HouseholdInfo?) -> String? {
        guard let variant = id.flatMap(variant) else { return String(localized: "The recipe isn't here, so its allergens can't be checked.") }
        return AllergyCheck(variant.current.checks, eaters: eaters, in: household).planQuestion
    }

    /// "Bean stew", or "Bean stew · Without sausages" when the recipe has several variants.
    func title(of dish: PlannedMeal) -> String {
        guard let id = dish.variantID else { return String(localized: "This recipe was deleted") }
        guard let recipe = recipe(ofVariant: id) else { return String(localized: "This recipe couldn't be loaded") }
        return recipe.variants.count > 1 ? "\(recipe.title) · \(variant(id)?.name ?? "")" : recipe.title
    }
}
