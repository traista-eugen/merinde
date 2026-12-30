import SwiftUI

/// Household sheet → You → Daily calories
/// ([Your part of a dish](../../../../docs/design/pantry-plan-list.md#your-part-of-a-dish)). Only for the person themselves.
struct CaloriesView: View {
    @Environment(CalorieGoalModel.self) private var calories
    @Environment(\.dismiss) private var dismiss
    /// They agreed just now. It is sent with the goal.
    @State private var hasAgreed = false

    var body: some View {
        Group {
            if calories.goal != nil || hasAgreed {
                CalorieGoalPage(onDeleted: { dismiss() })
            } else if calories.isKnown {
                CalorieConsent(onAgree: { hasAgreed = true }, onDecline: { dismiss() })
            } else if let message = calories.errorMessage {
                ContentUnavailableView {
                    Label("Couldn't load", systemImage: "exclamationmark.circle")
                } description: {
                    Text(verbatim: message)
                } actions: {
                    Button("Try again") { Task { await calories.load() } }.buttonStyle(.borderedProminent)
                }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.paper)
        .navigationTitle("Daily calories")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { calories.clearError() }
        .task { await calories.load() }
    }
}

/// What someone agrees to before they type a goal. When this says something else, `CalorieGoal.consentVersion` is another.
private struct CalorieConsent: View {
    let onAgree: () -> Void
    let onDecline: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("How much of the food is yours")
                        .font(.title2.bold()).fontDesign(.serif).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
                    Text("Type how many calories you want a day. At every meal you'll see your part of what everyone eats.")
                        .foregroundStyle(Color.inkSecondary)
                }
                point("lock", "Only you see your goal",
                    "The others see how many servings you take, to fill the plates. Over several meals they can work the goal out fairly closely.")
                point("sparkles", "The AI doesn't get the number", "It's only told whether a dish should be light, medium or hearty.")
                point("trash", "Delete it any time", "It's gone at once, and there's no history.")
                Text("For adults only. Not for pregnancy, breastfeeding or eating disorders; ask a doctor then.")
                    .font(.subheadline)
                    .foregroundStyle(Color.ink)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .padding(20)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                Button(action: onAgree) { Text("I'm over 18 and I agree").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                Button(action: onDecline) { Text("Not now").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderless)
            }
            .controlSize(.large)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .padding(16)
            .background(Color.paper)
        }
    }

    private func point(_ symbol: String, _ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).foregroundStyle(Color.ink)
                Text(text).font(.subheadline).foregroundStyle(Color.inkSecondary)
            }
        } icon: {
            Image(systemName: symbol).foregroundStyle(Color.accentColor)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The number, its split over the meals, and turning it off.
private struct CalorieGoalPage: View {
    @Environment(CalorieGoalModel.self) private var calories
    @Environment(Connectivity.self) private var connectivity
    @Environment(\.dynamicTypeSize) private var typeSize
    let onDeleted: () -> Void

    /// As typed. The app never puts a number there that nobody chose.
    @State private var typed = ""
    /// What was typed isn't possible, and why.
    @State private var problem: String?
    @State private var isSplitting = false
    @State private var asksDelete = false
    @FocusState private var isTyping: Bool

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    number
                    if let problem { Text(verbatim: problem).font(.subheadline).foregroundStyle(Color.ink) }
                    if calories.goal == nil {
                        Button {
                            isTyping = false
                            commit()
                        } label: { Text("Save").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .disabled(typed.isEmpty || calories.isSaving)
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Label("Only you see this", systemImage: "lock").font(.subheadline).foregroundStyle(Color.inkSecondary).textCase(nil)
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if let message = calories.errorMessage {
                        Label(message, systemImage: "exclamationmark.circle").foregroundStyle(Color.beet)
                    }
                    Text("Between 1,200 and 4,500. The app doesn't suggest a number.")
                    if !connectivity.isOnline { Text("Needs internet") }
                }
            }
            .listRowBackground(Color.card)
            if let goal = calories.goal { split(goal) }
            Section {
                DisclosureGroup("How it's worked out") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Every meal gets its share of your goal. Your part is as many servings of the dish as come to that, in quarters, from ½ to 2.")
                        Text("For a dish without calories, your usual portion counts. On a recipe opened from the plan you can take more or less, for that meal only.")
                    }
                    .font(.subheadline)
                    .foregroundStyle(Color.inkSecondary)
                }
            } footer: {
                Text("The numbers are approximate. For medical needs, follow your doctor's advice. Not for pregnancy, breastfeeding or eating disorders.")
            }
            .listRowBackground(Color.card)
            if calories.goal != nil {
                Section {
                    Button(role: .destructive) { asksDelete = true } label: {
                        HStack {
                            Text("Turn off and delete the goal").foregroundStyle(Color.beet)
                            if calories.isDeleting {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(calories.isSaving)
                    .confirmationDialog("Delete your calorie goal?", isPresented: $asksDelete, titleVisibility: .visible) {
                        Button("Turn off and delete", role: .destructive) { Task { if await calories.delete(), calories.goal == nil { onDeleted() } } }
                    } message: {
                        Text("It's gone at once. In the plan, your usual portion counts again.")
                    }
                }
                .listRowBackground(Color.card)
            }
        }
        .disabled(!connectivity.isOnline || calories.isDeleting)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .announces(problem ?? calories.errorMessage)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { isTyping = false }
            }
        }
        .onChange(of: calories.goal?.kcal, initial: true) { if !isTyping { show() } }
        .onChange(of: isTyping) { if !isTyping, calories.goal != nil { commit() } }
        .sheet(isPresented: $isSplitting) { if let goal = calories.goal { SplitSheet(goal: goal) } }
    }

    private var number: some View {
        // Not two views to choose from: the field would lose the keyboard.
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                TextField("Calories", text: $typed)
                    .keyboardType(.numberPad)
                    .focused($isTyping)
                    .font(.system(.title, design: .serif).bold())
                    .foregroundStyle(Color.ink)
                    .fixedSize(horizontal: !typed.isEmpty, vertical: false)
                    .accessibilityLabel("Calories a day")
                Text(verbatim: "kcal").foregroundStyle(Color.inkSecondary).fixedSize()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let kcal = calories.goal?.kcal {
                Stepper("Calories a day", value: Binding { kcal } set: { step(to: $0, from: kcal) }, in: CalorieGoal.range, step: CalorieGoal.step)
                    .labelsHidden()
                    .disabled(isTyping)
                    .accessibilityValue(Text(verbatim: "\(kcal) kcal"))
            }
        }
    }

    private func split(_ goal: CalorieGoal) -> some View {
        Section {
            ForEach(Meal.allCases, id: \.self) { meal in
                Button { isSplitting = true } label: {
                    LabeledContent {
                        Text(verbatim: "\(PortionText.percent(goal.shares[meal])) · \(PortionText.calories(goal.kcal(for: meal)))")
                            .monospacedDigit()
                            .foregroundStyle(Color.inkSecondary)
                    } label: {
                        Text(meal.title).foregroundStyle(Color.ink)
                    }
                }
            }
        } header: {
            Text("By meal")
        } footer: {
            Text("Tap a meal to change its share.")
        }
        .listRowBackground(Color.card)
    }

    private func show() {
        typed = calories.goal.map { NutritionText.number(Double($0.kcal), to: 1) } ?? ""
        problem = nil
    }

    private func commit() {
        guard let kcal = Int(typed.filter(\.isNumber)) else { return show() }
        guard kcal >= CalorieGoal.range.lowerBound else { return problem = CalorieGoalModel.tooLow }
        guard kcal <= CalorieGoal.range.upperBound else { return problem = String(localized: "At most 4,500 kcal.") }
        save(kcal)
    }

    private func step(to kcal: Int, from old: Int) {
        // From 1,730 to 1,750 or 1,700.
        let step = CalorieGoal.step
        let even = kcal > old ? (old / step + 1) * step : (old - 1) / step * step
        save(min(max(even, CalorieGoal.range.lowerBound), CalorieGoal.range.upperBound))
    }

    private func save(_ kcal: Int) {
        problem = nil
        var goal = calories.goal ?? CalorieGoal(kcal: kcal)
        goal.kcal = kcal
        guard goal != calories.goal else { return show() }
        Task {
            // When it isn't saved, what was typed first stays to be tried again.
            if await calories.save(goal) || calories.goal != nil { show() }
        }
    }
}

/// How much of the day each meal is. Saved together, as they have to make 100.
private struct SplitSheet: View {
    @Environment(CalorieGoalModel.self) private var calories
    @Environment(Connectivity.self) private var connectivity
    @Environment(\.dismiss) private var dismiss
    @State private var goal: CalorieGoal
    @State private var isSaving = false

    init(goal: CalorieGoal) { _goal = State(initialValue: goal) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Meal.allCases, id: \.self) { meal in
                        Stepper(value: Binding { goal.shares[meal] } set: { goal.shares[meal] = $0 }, in: 0...CalorieGoal.Shares.total, step: 5) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(meal.title).foregroundStyle(Color.ink)
                                Text(verbatim: "\(PortionText.percent(goal.shares[meal])) · \(PortionText.calories(goal.kcal(for: meal)))")
                                    .font(.footnote).monospacedDigit().foregroundStyle(Color.inkSecondary)
                            }
                        }
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        let (together, whole) = (PortionText.percent(goal.shares.together), PortionText.percent(CalorieGoal.Shares.total))
                        Text(goal.shares.isWhole ? "Together: \(together)" : "Together: \(together). They have to make \(whole).")
                            .monospacedDigit()
                        if let message = calories.errorMessage {
                            Label(message, systemImage: "exclamationmark.circle").foregroundStyle(Color.beet)
                        }
                    }
                }
                .listRowBackground(Color.card)
                if goal.shares != CalorieGoal.Shares() {
                    Section { Button("Back to the usual split") { goal.shares = CalorieGoal.Shares() } }.listRowBackground(Color.card)
                }
            }
            .disabled(isSaving)
            .scrollContentBackground(.hidden)
            .background(Color.paper)
            .navigationTitle("By meal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(!goal.shares.isWhole || isSaving || !connectivity.isOnline)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear { calories.clearError() }
    }

    private func save() {
        // The number may have changed on another phone meanwhile.
        goal.kcal = calories.goal?.kcal ?? goal.kcal
        isSaving = true
        Task {
            if await calories.save(goal) { dismiss() }
            isSaving = false
        }
    }
}
