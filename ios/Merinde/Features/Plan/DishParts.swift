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
            let shares = DishShares(dish, cooking: open.servings(of: variant))
            let own = me.flatMap { me in dish.parts.first { $0.person == me } }
            VStack(alignment: .leading, spacing: 16) {
                if dish.parts.count > 1 { together(shares) }
                if let own { OwnPartCard(dish: dish, part: own, shares: shares, nutrition: variant.current.nutrition, content: variant.current.content) { isSharing = true } }
                if let me, let goal = calories.goal { OwnDayCard(day: dish.place.day, person: me, goal: goal) }
            }
            .sheet(isPresented: $isSharing) {
                WhoTakesSheet(id: dish.id, title: title, picked: open.servings(of: variant))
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
    let onWeigh: () -> Void

    @State private var didFail = false

    /// What it is as long as nobody takes more or less, and whether that comes to the meal's share of the goal.
    private var workedOut: (size: Double, fits: Bool) {
        let portion = household.household?.members.first { $0.userID == part.person }?.portion ?? 1
        let byGoal = calories.goal.flatMap { goal in nutrition?.perServing.flatMap { goal.part(of: dish.place.meal, perServing: $0.kcal) } }
        return byGoal ?? (portion, true)
    }

    var body: some View {
        let workedOut = workedOut, own = OwnPart(dish, of: part.person, nutrition)
        VStack(alignment: .leading, spacing: 10) {
            Text("Your part").font(.headline).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
            PortionStepper(size: part.size) { set(calories.isKnown && $0 == workedOut.size ? nil : $0, shown: $0) }
                .disabled(!connectivity.isOnline)
            if let kcal = own?.kcal {
                let shown = NutritionText.number(kcal, to: 10)
                if !workedOut.fits, part.size == workedOut.size {
                    let servings = PortionText.servings(part.size)
                    Text(part.size > 1 ? "Even \(servings) are about \(shown) kcal." : "Even \(servings) is about \(shown) kcal.").monospacedDigit()
                } else {
                    Text("about \(shown) kcal")
                        .monospacedDigit()
                        .accessibilityLabel(Text(verbatim: PortionText.spokenCalories(kcal)))
                }
                if let nutrition, let missing = NutritionText.missing(nutrition, in: content) { Text(verbatim: missing).font(.footnote) }
            }
            // As long as nobody knows whether they have a goal, nobody knows what it would be.
            if calories.isKnown, part.size != workedOut.size {
                Button("Back to \(PortionText.servings(workedOut.size))") { set(nil, shown: workedOut.size) }
                    .buttonStyle(LinkButtonStyle())
                    .disabled(!connectivity.isOnline)
            }
            if let weight = shares.weight(part.size), let unit = shares.amount?.unit {
                Text(verbatim: PortionText.weight(weight, unit))
                    .foregroundStyle(Color.ink)
                    .monospacedDigit()
                    .accessibilityLabel(Text(verbatim: PortionText.spokenWeight(weight, unit)))
            } else {
                Button("See grams: weigh the cooked dish", action: onWeigh).buttonStyle(LinkButtonStyle())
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

/// How to share out a cooked dish, for the whole table: no calories, and not a word about anyone's goal.
struct WhoTakesSheet: View {
    @Environment(PlanModel.self) private var plan
    @Environment(HouseholdModel.self) private var household
    @Environment(Connectivity.self) private var connectivity
    @Environment(\.dismiss) private var dismiss
    let id: PlannedMeal.ID
    let title: String
    /// The servings on the recipe's page, for a dish that isn't marked as cooked yet.
    let picked: Int?

    @State private var typed = ""
    @State private var unit = CookedDish.Unit.g
    @State private var problem: String?
    @State private var isSaving = false
    @FocusState private var isTyping: Bool

    private var dish: PlannedMeal? { plan.meals.first { $0.id == id } }

    var body: some View {
        NavigationStack {
            Group {
                if let dish {
                    list(dish, DishShares(dish, cooking: picked))
                } else {
                    ContentUnavailableView("It isn't in the plan any more", systemImage: "calendar")
                }
            }
            .background(Color.paper)
            .navigationTitle("Who takes how much")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        isTyping = false
                        if let dish, isChanged(dish) { save(dish, thenClose: true) } else { dismiss() }
                    }
                    .disabled(isSaving)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onChange(of: dish?.cooked.amount, initial: true) { if !isTyping { show() } }
    }

    private func list(_ dish: PlannedMeal, _ shares: DishShares) -> some View {
        List {
            Section {
                ForEach(shares.parts, id: \.person) { part in
                    row(household.household.name(of: part.person), PortionText.servings(part.size), shares.weight(part.size), shares)
                }
                if shares.left > 0 { row(String(localized: "What is left"), PortionText.servings(shares.left), shares.leftWeight, shares) }
            } header: {
                Text(verbatim: "\(title) · \(dish.place.title)").textCase(nil)
            } footer: {
                if shares.isTooLittle, let rest = PortionText.rest(shares) { Text(verbatim: rest) }
            }
            .listRowBackground(Color.card)
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Text("How much came out, without the pot?").foregroundStyle(Color.ink)
                    HStack(spacing: 12) {
                        TextField("Amount", text: $typed)
                            .keyboardType(.numberPad)
                            .focused($isTyping)
                            .font(.title3.bold())
                            .monospacedDigit()
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .background(Color.fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        Picker("Unit", selection: $unit) {
                            ForEach(CookedDish.Unit.allCases, id: \.self) { Text(verbatim: $0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(Color.beet)
                    }
                    HStack(spacing: 16) {
                        Button("Save") {
                            isTyping = false
                            save(dish)
                        }
                        .disabled(!isChanged(dish))
                        if dish.cooked.amount != nil {
                            Button("Clear") {
                                (typed, isTyping) = ("", false)
                                store(nil, dish)
                            }
                        }
                        if isSaving { ProgressView() }
                    }
                    .buttonStyle(LinkButtonStyle())
                }
                .padding(.vertical, 4)
                .disabled(!connectivity.isOnline || isSaving)
            } footer: {
                if !connectivity.isOnline {
                    Text("Needs internet")
                } else if dish.cooked.amount == nil {
                    Text("Water boils off, so weigh or measure the cooked dish to see grams.")
                }
            }
            .listRowBackground(Color.card)
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .announces(problem)
    }

    private func row(_ name: String, _ servings: String, _ weight: Double?, _ shares: DishShares) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name).foregroundStyle(Color.ink)
                Text(verbatim: servings).font(.footnote).foregroundStyle(Color.inkSecondary)
            }
            Spacer(minLength: 0)
            if let weight, let unit = shares.amount?.unit {
                Text(verbatim: PortionText.weight(weight, unit))
                    .font(.headline)
                    .foregroundStyle(Color.ink)
                    .accessibilityLabel(Text(verbatim: PortionText.spokenWeight(weight, unit)))
            }
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }

    /// Nil when nothing is typed.
    private var value: Int? { Int(typed.filter(\.isNumber)) }

    private func isChanged(_ dish: PlannedMeal) -> Bool {
        value != dish.cooked.amount?.value || (value != nil && unit != dish.cooked.amount?.unit)
    }

    private func show() {
        typed = dish?.cooked.amount.map { NutritionText.number(Double($0.value), to: 1) } ?? ""
        if let amount = dish?.cooked.amount { unit = amount.unit }
        problem = nil
    }

    private func save(_ dish: PlannedMeal, thenClose: Bool = false) {
        guard let value else { return store(nil, dish, thenClose: thenClose) }
        guard CookedDish.Amount.range.contains(value) else {
            problem = String(localized: "Between 1 and 50,000.")
            return
        }
        store(CookedDish.Amount(value: value, unit: unit), dish, thenClose: thenClose)
    }

    private func store(_ amount: CookedDish.Amount?, _ dish: PlannedMeal, thenClose: Bool = false) {
        (problem, isSaving) = (nil, true)
        // It is for as many servings as the page shows, when that isn't what is planned.
        let servings = amount == nil || dish.isCooked || picked == (dish.cooked.servings ?? dish.planned) ? nil : picked
        Task {
            if await plan.setAmount(amount, servings: servings, dish.id) {
                if thenClose { dismiss() } else { show() }
            } else {
                problem = String(localized: "Couldn't save the change")
            }
            isSaving = false
        }
    }
}
