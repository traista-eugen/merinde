import SwiftUI

/// Under the servings of a recipe opened from the plan: the person's own part, their day against their goal, and who takes
/// how much ([designs](../../../../docs/design/recipes.md#who-takes-how-much)).
struct DishParts: View {
    @Environment(PlanModel.self) private var plan
    @Environment(HouseholdModel.self) private var household
    @Environment(CalorieGoalModel.self) private var calories
    let open: OpenMeal
    let title: String
    let variant: RecipeVariant

    @State private var isSharing = false

    var body: some View {
        let me = household.household?.currentUserID
        // Not for another variant than the planned one: nobody takes a part of that.
        if let dish = plan.dish(of: open, showing: variant.id, for: me) {
            let shares = DishShares(dish, cooking: open.servings(of: variant), of: variant.current.content, title: title)
            let own = me.flatMap { me in dish.parts.first { $0.person == me } }
            VStack(alignment: .leading, spacing: 16) {
                if dish.parts.count > 1 { together(shares) }
                if let own { OwnPartCard(dish: dish, part: own, shares: shares, nutrition: variant.current.nutrition, content: variant.current.content) }
                if let me, let goal = calories.goal { OwnDayCard(day: dish.place.day, person: me, goal: goal) }
            }
            .sheet(isPresented: $isSharing) {
                WhoTakesSheet(id: dish.id, title: title, picked: open.servings(of: variant), content: variant.current.content)
            }
        }
    }

    private func together(_ shares: DishShares) -> some View {
        Button { isSharing = true } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: PortionText.parts(shares, in: household.household)).foregroundStyle(Color.ink)
                    if let rest = PortionText.rest(shares) { Text(verbatim: rest).foregroundStyle(Color.inkSecondary) }
                }
                .font(.subheadline)
                .monospacedDigit()
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.inkSecondary).accessibilityHidden(true)
            }
            .padding(16)
            .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: spoken(shares)))
        .accessibilityHint("Shows who takes how much")
    }

    private func spoken(_ shares: DishShares) -> String {
        let parts = shares.parts.map { "\(household.household.name(of: $0.person)): \(PortionText.servings($0.size))" }
        return (parts + [PortionText.rest(shares)].compactMap(\.self)).joined(separator: ", ")
    }
}

/// "Your part": more or less of this dish, for this meal only.
private struct OwnPartCard: View {
    @Environment(PlanModel.self) private var plan
    @Environment(HouseholdModel.self) private var household
    @Environment(CalorieGoalModel.self) private var calories
    @Environment(Connectivity.self) private var connectivity
    let dish: PlannedMeal
    let part: EaterPart
    let shares: DishShares
    let nutrition: RecipeNutrition?
    let content: RecipeContent

    @State private var didFail = false

    var body: some View {
        let portion = household.household?.members.first { $0.userID == part.person }?.portion
        let workedOut = calories.isKnown ? WorkedOutPart(of: dish, nutrition, portion: portion, goal: calories.goal) : nil
        let own = OwnPart(dish, of: part.person, nutrition)
        VStack(alignment: .leading, spacing: 10) {
            Text("Your part").font(.headline).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
            PortionStepper(size: part.size) { set($0 == workedOut?.size ? nil : $0, shown: $0) }
                .disabled(!connectivity.isOnline)
            if let weight = shares.weight(part.size) {
                Text(verbatim: PortionText.rawWeight(weight)).monospacedDigit().accessibilityLabel(Text(verbatim: PortionText.spokenRawWeight(weight)))
            }
            if let kcal = own?.kcal {
                let shown = NutritionText.number(kcal, to: 10)
                if let workedOut, !workedOut.fits, part.size == workedOut.size {
                    let servings = PortionText.servings(part.size)
                    Text(part.size > 1 ? "Even \(servings) are about \(shown) kcal." : "Even \(servings) is about \(shown) kcal.").monospacedDigit()
                } else {
                    Text("about \(shown) kcal")
                        .monospacedDigit()
                        .accessibilityLabel(Text(verbatim: PortionText.spokenCalories(kcal)))
                }
                if let nutrition, let missing = NutritionText.missing(nutrition, in: content) { Text(verbatim: missing).font(.footnote) }
            }
            if let workedOut, part.size != workedOut.size {
                Button("Back to \(PortionText.servings(workedOut.size))") { set(nil, shown: workedOut.size) }
                    .buttonStyle(LinkButtonStyle())
                    .disabled(!connectivity.isOnline)
            }
            if didFail {
                Label("Couldn't save the change", systemImage: "exclamationmark.circle").foregroundStyle(Color.beet)
            } else if !connectivity.isOnline {
                Text("Needs internet").font(.footnote)
            }
        }
        .font(.subheadline)
        .foregroundStyle(Color.inkSecondary)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .announces(didFail ? String(localized: "Couldn't save the change") : nil)
    }

    private func set(_ size: Double?, shown: Double) {
        didFail = false
        Task { didFail = await !plan.setPart(size, shown: shown, dish.id, of: part.person) }
    }
}

/// A line of text to tap: grey when it can't be, and tall enough for a finger.
private struct LinkButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? Color.accentColor : Color.inkSecondary)
            .opacity(configuration.isPressed ? 0.5 : 1)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }
}

/// How to share out a dish, for the whole table: no calories, and not a word about anyone's goal.
struct WhoTakesSheet: View {
    @Environment(PlanModel.self) private var plan
    @Environment(HouseholdModel.self) private var household
    @Environment(\.dismiss) private var dismiss
    let id: PlannedMeal.ID
    let title: String
    /// The servings on the recipe's page, for a dish that isn't marked as cooked yet.
    let picked: Int?
    let content: RecipeContent

    var body: some View {
        NavigationStack {
            Group {
                if let dish = plan.meals.first(where: { $0.id == id }) {
                    list(dish, DishShares(dish, cooking: picked, of: content, title: title))
                } else {
                    ContentUnavailableView("It isn't in the plan any more", systemImage: "calendar")
                }
            }
            .background(Color.paper)
            .navigationTitle("Who takes how much")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func list(_ dish: PlannedMeal, _ shares: DishShares) -> some View {
        List {
            Section {
                ForEach(shares.parts, id: \.person) { part in
                    row(household.household.name(of: part.person), PortionText.servings(part.size), shares.weight(part.size))
                }
                if shares.left > 0 { row(String(localized: "What is left"), PortionText.servings(shares.left), shares.leftWeight) }
            } header: {
                Text(verbatim: "\(title) · \(dish.place.title)").textCase(nil)
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if shares.isTooLittle, let rest = PortionText.rest(shares) { Text(verbatim: rest) }
                    if shares.parts.contains(where: { shares.weight($0.size) != nil }) {
                        Text("The grams are approximate, and of the raw ingredients in the recipe. No need to weigh anything.")
                    }
                }
            }
            .listRowBackground(Color.card)
        }
        .scrollContentBackground(.hidden)
    }

    private func row(_ name: String, _ servings: String, _ weight: Double?) -> some View {
        // Under each other when there is no room next to each other.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                person(name, servings)
                Spacer(minLength: 0)
                grams(weight)
            }
            VStack(alignment: .leading, spacing: 6) {
                person(name, servings)
                grams(weight)
            }
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }

    private func person(_ name: String, _ servings: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: name).foregroundStyle(Color.ink)
            Text(verbatim: servings).font(.footnote).foregroundStyle(Color.inkSecondary)
        }
    }

    @ViewBuilder
    private func grams(_ weight: Double?) -> some View {
        if let weight {
            Text(verbatim: PortionText.weight(weight))
                .font(.headline)
                .foregroundStyle(Color.ink)
                .accessibilityLabel(Text(verbatim: PortionText.spokenWeight(weight)))
        }
    }
}
