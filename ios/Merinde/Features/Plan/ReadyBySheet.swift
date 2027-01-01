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

    private static let notes = "notes"

    private let recipe: Recipe
    /// As it was when the sheet opened.
    private let variant: RecipeVariant
    /// Nil from a recipe, which goes into the plan with this.
    private let meal: PlannedMeal?
    /// Those who were left out of the recipe by hand count again.
    private let onUndo: (Set<UUID>) -> Void
    /// "Start now", for the time that is picked.
    private let onCook: (Date) -> Void
    /// It is on the stove already, so "Start now" goes back to it.
    private let goesOn: Bool

    @State private var place: MealPlace
    @State private var draft = TimingDraft()
    @State private var isSaving = false
    @State private var didFail = false
    @Environment(\.dynamicTypeSize) private var typeSize

    /// `place` is where to start for a recipe that isn't planned yet.
    init(
        recipe: Recipe, variant: RecipeVariant, meal: PlannedMeal?, place: MealPlace? = nil, onUndo: @escaping (Set<UUID>) -> Void = { _ in },
        goesOn: Bool, onCook: @escaping (Date) -> Void
    ) {
        (self.recipe, self.variant, self.meal, self.onUndo, self.goesOn, self.onCook) = (recipe, variant, meal, onUndo, goesOn, onCook)
        _place = State(initialValue: meal?.place ?? place ?? MealPlace(day: Day(), meal: .dinner))
    }

    /// With the newest checks and step times.
    private var current: RecipeVariant { recipes.recipe(recipe.id)?.variants.first { $0.id == variant.id } ?? variant }
    private var usual: TimeOfDay? { household.household?.mealTimes[place.meal] }
    /// Of the meal, or of the one the recipe takes the place of: it stays until something else is picked.
    private var planned: MealTiming? {
        (meal ?? plan.meal(at: place).flatMap { $0.isCooked ? nil : $0 }).map { MealTiming(ready: $0.timing.ready, cook: plan.cook(of: $0)) }
    }

    private var shownChoice: TimingDraft.Choice { draft.choice(for: planned, usual: usual) }
    private var pickedTime: TimeOfDay { draft.time(for: planned, place.meal, usual: usual) }
    private var ready: ReadyTime { draft.ready(for: planned, place.meal, usual: usual) }
    private var pickedCook: UUID? { draft.cook(for: planned, in: household.household) }
    private var members: [HouseholdMember] { household.household?.members ?? [] }

    var body: some View {
        let current = current
        let check = recipes.check(current, of: recipe.id, in: household.household)
        // Very large, they would take the whole screen above the button, so they scroll, the allergies first.
        let scrolls = typeSize.isAccessibilitySize
        let replaced = meal == nil ? plan.dishes(at: place) : [], breaks = meal == nil ? check : AllergyCheck()
        ScrollViewReader { scroll in
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if meal == nil {
                    if scrolls { PlanningNotes(replaced: [], check: breaks, didFail: false).id(Self.notes) }
                    if recipes.mayBeOutdated { OutdatedAllergiesCard() }
                    VStack(spacing: 10) { MealPlacePicker(place: $place) }.padding(.vertical, 10).padding(.horizontal, 16).cardBackground()
                    if scrolls { PlanningNotes(replaced: replaced, check: AllergyCheck(), didFail: false) }
                }
                Picker("Ready by", selection: Binding { shownChoice } set: { draft.choice = $0 }) {
                    if usual != nil { Text("Usual time").tag(TimingDraft.Choice.usual) }
                    Text("Another time").tag(TimingDraft.Choice.other)
                    Text("No set time").tag(TimingDraft.Choice.never)
                }
                .pickerStyle(.segmented)
                if shownChoice == .other {
                    TimePicker(time: Binding { pickedTime } set: { (draft.time, draft.choice) = ($0, .other) }, label: String(localized: "Ready by"), style: .wheels)
                        .frame(maxWidth: .infinity)
                }
                // What is too late changes while the sheet is open.
                TimelineView(.everyMinute) { context in startCard(current, now: max(context.date, Date())) }
                if ready != .never, current.current.times == nil { StepTimesCard(variant: current) }
                if members.count > 1 { cooks }
                if let meal, plan.dishes(at: meal.place).count > 1 {
                    Text("The time is for the whole meal. Who cooks is only for this dish.").font(.footnote).foregroundStyle(Color.inkSecondary)
                }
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
        // What the button asks about now must be in sight.
        .onChange(of: check.planQuestion) { if scrolls { withAnimation { scroll.scrollTo(Self.notes, anchor: .top) } } }
        }
        .background(Color.paper)
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                // Always in sight: an allergy mustn't be below the wheel.
                PlanningNotes(replaced: scrolls ? [] : replaced, check: scrolls ? AllergyCheck() : breaks, didFail: didFail)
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
        let late = ready.time(usual: usual).map { CookingStart($0, on: place.day, version) }.flatMap { $0.isTooLate(at: now) ? $0 : nil }
        VStack(alignment: .leading, spacing: 12) {
            startText(variant, now: now)
            if let late, !version.content.steps.isEmpty {
                Button(goesOn ? "Back to cooking" : "Start now") {
                    dismiss()
                    onCook(late.ready)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .fontWeight(.semibold)
                .frame(minHeight: 44)
            }
        }
        .font(.subheadline)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground()
    }

    private func startText(_ variant: RecipeVariant, now: Date) -> some View {
        let version = variant.current
        return VStack(alignment: .leading, spacing: 6) {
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
        .foregroundStyle(Color.inkSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func title(_ text: String) -> some View {
        Text(verbatim: text).font(.title2.bold()).fontDesign(.serif).foregroundStyle(Color.ink)
    }

    private func servings(_ variant: RecipeVariant) -> Int? { meal == nil ? chosen ?? portions : meal?.planned }

    /// Only a number that someone picked on the recipe's page goes with it.
    private var chosen: Int? { PlanServings().chosen(picked: recipes.pickedServings(of: current), portions: portions) }
    private var portions: Int { recipes.portions(recipes.knownPeople.subtracting(recipes.leftOut(of: recipe.id))) ?? 1 }

    private var cooks: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Who cooks").font(.headline).foregroundStyle(Color.ink)
            FlowLayout {
                ForEach(members) { member in
                    let isOn = member.userID == pickedCook
                    Button { draft.cook = member.userID } label: {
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
        let timing = MealTiming(ready: ready, cook: pickedCook), place = place, servings = chosen
        let replaced = plan.dishes(at: place).map(\.id)
        // What the button said when it was tapped.
        let seen = recipes.check(current, of: recipe.id, in: household.household).planQuestion
        let tellsHere = timing.ready.time(usual: usual) != nil && timing.cook == household.household?.currentUserID
        (isSaving, didFail) = (true, false)
        Task {
            let isDone = if let meal {
                await change(meal, to: timing)
            } else {
                await add(timing, at: place, replacing: replaced, servings: servings, seen: seen)
            }
            if isDone {
                dismiss()
                if tellsHere { await reminders.timePicked() }
            }
            isSaving = false
        }
    }

    private func change(_ meal: PlannedMeal, to timing: MealTiming) async -> Bool {
        let before = MealTiming(ready: meal.timing.ready, cook: plan.cook(of: meal))
        didFail = await !plan.setTiming(TimingChange(from: before, to: timing), meal.id)
        return !didFail
    }

    /// True when the sheet has nothing more to say.
    private func add(_ timing: MealTiming, at place: MealPlace, replacing: [PlannedMeal.ID], servings: Int?, seen: String?) async -> Bool {
        switch await plan.add(
            recipe.id, variant, servings: servings, at: place, replacing: replacing, timing: timing, seen: seen, recipes, household) {
        case .failed: didFail = true
        // The sheet shows it now.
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
