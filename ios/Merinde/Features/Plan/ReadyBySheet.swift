import SwiftUI

/// When a meal should be ready, and so when to start
/// ([Ready by](../../../../docs/design/pantry-plan-list.md#ready-by-sheet-large)).
struct ReadyBySheet: View {
    @Environment(PlanModel.self) private var plan
    @Environment(RecipesModel.self) private var recipes
    @Environment(HouseholdModel.self) private var household
    @Environment(RemindersModel.self) private var reminders
    @Environment(Connectivity.self) private var connectivity
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.selectedTab) private var selectedTab
    @Environment(\.dismiss) private var dismiss

    private let recipe: Recipe
    /// As it was when the sheet opened.
    private let variant: RecipeVariant
    /// Nil from a recipe, which goes into the plan with this.
    private let meal: PlannedMeal?
    /// Those who were left out of the recipe by hand count again.
    private let onUndo: (Set<UUID>) -> Void

    private enum Choice { case usual, other, never }

    @State private var place: MealPlace
    /// Each nil until one is picked.
    @State private var choice: Choice?
    @State private var time: TimeOfDay?
    @State private var cook: UUID?
    @State private var isSaving = false
    @State private var didFail = false

    init(recipe: Recipe, variant: RecipeVariant, meal: PlannedMeal?, onUndo: @escaping (Set<UUID>) -> Void = { _ in }) {
        (self.recipe, self.variant, self.meal, self.onUndo) = (recipe, variant, meal, onUndo)
        _place = State(initialValue: meal?.place ?? MealPlace(day: Day(), meal: .dinner))
    }

    /// With the newest checks and step times.
    private var current: RecipeVariant { recipes.recipe(recipe.id)?.variants.first { $0.id == variant.id } ?? variant }
    private var usual: TimeOfDay? { household.household?.mealTimes[place.meal] }
    /// The meal, or the one the recipe takes the place of: its time and cook stay until others are picked.
    private var planned: PlannedMeal? { meal ?? plan.meal(at: place).flatMap { $0.isCooked ? nil : $0 } }

    private var shownChoice: Choice {
        let known: Choice = switch planned?.timing.ready {
        case .at: .other
        case .never: .never
        case .usual, nil: .usual
        }
        let shown = choice ?? known
        return shown == .usual && usual == nil ? .other : shown
    }

    private var pickedTime: TimeOfDay {
        if let time { return time }
        if case .at(let time) = planned?.timing.ready { return time }
        return usual ?? place.meal.suggestedTime
    }

    private var ready: ReadyTime {
        switch shownChoice {
        case .usual: .usual
        case .other: .at(pickedTime)
        case .never: .never
        }
    }

    private var members: [HouseholdMember] { household.household?.members ?? [] }

    /// Whoever sets the time, until someone is picked.
    private var pickedCook: UUID? {
        let known = cook ?? planned.flatMap(plan.cook)
        return members.contains { $0.userID == known } ? known : household.household?.currentUserID
    }

    var body: some View {
        let current = current
        let check = recipes.check(current, of: recipe.id, in: household.household)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if meal == nil {
                    VStack(spacing: 10) { MealPlacePicker(place: $place) }.padding(.vertical, 10).padding(.horizontal, 16).cardBackground()
                }
                Picker("Ready by", selection: Binding { shownChoice } set: { choice = $0 }) {
                    if usual != nil { Text("Usual time").tag(Choice.usual) }
                    Text("Another time").tag(Choice.other)
                    Text("No set time").tag(Choice.never)
                }
                .pickerStyle(.segmented)
                if shownChoice == .other {
                    TimePicker(time: Binding { pickedTime } set: { (time, choice) = ($0, .other) }, label: String(localized: "Ready by"), style: .wheels)
                        .frame(maxWidth: .infinity)
                }
                // What is too late changes while the sheet is open.
                TimelineView(.everyMinute) { context in startCard(current, now: max(context.date, Date())) }
                if ready != .never, current.current.times == nil { StepTimesCard(variant: current) }
                if members.count > 1 { cooks }
                if meal == nil {
                    let away = check.notEating(in: household.household)
                    if !away.isEmpty {
                        NotEatingRow(names: away.map(\.name)) {
                            onUndo(recipes.leftOut(of: recipe.id))
                            recipes.countEveryone(in: recipe.id)
                        }
                    }
                }
            }
            .padding(20)
            .disabled(isSaving)
        }
        .background(Color.paper)
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                // Always in sight: an allergy mustn't be below the wheel.
                PlanningNotes(replaced: meal == nil ? plan.meal(at: place) : nil, check: meal == nil ? check : AllergyCheck(), didFail: didFail)
                Button { save() } label: {
                    Text(meal != nil ? "Save" : check.planQuestion == nil ? "Add to plan" : "Plan it anyway").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isSaving || !connectivity.isOnline)
            }
            .padding(16)
            .background(Color.paper)
        }
        .presentationDetents([.large])
        .task { await plan.load() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            CoverTile(title: recipe.title, cover: recipe.cover)
            VStack(alignment: .leading, spacing: 2) {
                Text("Ready by…").font(.title2.bold()).fontDesign(.serif).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
                Text(verbatim: meal == nil ? recipe.title : "\(recipe.title) · \(place.day.shortWeekday)")
                    .font(.subheadline).foregroundStyle(Color.inkSecondary)
            }
            Spacer(minLength: 0)
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.footnote.bold())
                    .foregroundStyle(Color.inkSecondary)
                    .frame(width: 30, height: 30)
                    .background(Color.fill, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Close")
        }
    }

    @ViewBuilder
    private func startCard(_ variant: RecipeVariant, now: Date) -> some View {
        let version = variant.current
        VStack(alignment: .leading, spacing: 6) {
            if let time = ready.time(usual: usual) {
                let start = CookingStart(time, on: place.day, version)
                if start.isTooLate(at: now) {
                    title(ReadyByText.startingNow(start, now: now))
                    Text("You chose \(time.shown). There won't be a reminder.")
                } else {
                    title(ReadyByText.sentence(start, on: place.day))
                    Text(ReadyByText.duration(version)).accessibilityLabel(ReadyByText.duration(version, Amount.spokenMinutes))
                    if let night = ReadyByText.night(start, now: now) { Label(night, systemImage: "moon") }
                }
                if let shown = servings(variant), let note = StepTimesText.servings(written: version.content.servings, shown: shown) { Text(note) }
            } else {
                Text("Without a time there's no reminder.")
            }
        }
        .font(.subheadline)
        .foregroundStyle(Color.inkSecondary)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground()
        .accessibilityElement(children: .combine)
    }

    private func title(_ text: String) -> some View {
        Text(verbatim: text).font(.title2.bold()).fontDesign(.serif).foregroundStyle(Color.ink)
    }

    private func servings(_ variant: RecipeVariant) -> Int? { meal == nil ? recipes.servings(of: variant) : meal?.servings }

    private var cooks: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Who cooks").font(.headline).foregroundStyle(Color.ink)
            FlowLayout {
                ForEach(members) { member in
                    let isOn = member.userID == pickedCook
                    Button { cook = member.userID } label: {
                        Text(verbatim: household.household?.shownName(of: member) ?? "").modifier(FilledChip(isOn: isOn))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
            Text("The cook's phone gets the reminder. If you pick someone else, their phone finds out when they open Merinde.")
                .font(.footnote)
                .foregroundStyle(Color.inkSecondary)
        }
    }

    private func save() {
        let timing = MealTiming(ready: ready, cook: pickedCook)
        let tellsHere = timing.ready.time(usual: usual) != nil && timing.cook == household.household?.currentUserID
        (isSaving, didFail) = (true, false)
        Task {
            let isDone = if let meal { await change(meal, to: timing) } else { await add(timing) }
            if isDone {
                dismiss()
                if tellsHere { await reminders.timePicked() }
            }
            isSaving = false
        }
    }

    private func change(_ meal: PlannedMeal, to timing: MealTiming) async -> Bool {
        let change = TimingChange(
            ready: timing.ready == meal.timing.ready ? nil : timing.ready, cook: timing.cook == plan.cook(of: meal) ? nil : timing.cook)
        didFail = await !plan.setTiming(change, meal.id)
        return !didFail
    }

    /// True when the sheet has nothing more to say.
    private func add(_ timing: MealTiming) async -> Bool {
        let place = place
        let seen = recipes.check(current, of: recipe.id, in: household.household).planQuestion
        switch await plan.add(
            recipe.id, variant, servings: recipes.servings(of: current), at: place, replacing: plan.meal(at: place)?.id, timing: timing,
            seen: seen, recipes, household) {
        case .failed: didFail = true
        // The sheet shows it now, above the button.
        case .asks: break
        case .notAll: return true
        case .all:
            toasts.show(String(localized: "Planned: \(place.title)"), actionTitle: String(localized: "Open")) {
                plan.path = []
                selectedTab.wrappedValue = .plan
            }
            return true
        }
        return false
    }
}

private extension View {
    func cardBackground() -> some View { background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous)) }
}

/// In the plan, when it has starts that this phone won't tell about.
struct StartRemindersOffNote: View {
    @Environment(RemindersModel.self) private var reminders
    @Environment(\.openURL) private var openURL

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                text
                button
            }
            VStack(alignment: .leading, spacing: 8) {
                text
                button
            }
        }
        .font(.subheadline)
    }

    private var text: some View {
        Label {
            Text("The plan shows when to start, but the phone won't remind you.").foregroundStyle(Color.ink)
        } icon: {
            Image(systemName: "bell.slash").foregroundStyle(Color.saffron)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var button: some View {
        Button("Turn on") {
            if reminders.permission == .denied {
                openURL(URL(string: UIApplication.openNotificationSettingsURLString)!)
            } else {
                Task { await reminders.askIfNeeded() }
            }
        }
        .buttonStyle(.borderless)
        .fontWeight(.semibold)
    }
}
