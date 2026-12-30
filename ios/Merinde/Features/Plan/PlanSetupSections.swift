import SwiftUI

/// Which days and meals to plan, for whom: list sections, on an empty plan and in "Change days"
/// ([Plan](../../../../docs/design/pantry-plan-list.md#plan-tab-root)).
struct PlanSetupSections: View {
    @Environment(PlanModel.self) private var plan
    @Environment(HouseholdModel.self) private var household
    @Environment(Connectivity.self) private var connectivity
    @Environment(\.dynamicTypeSize) private var typeSize

    var onPlan: () -> Void = {}

    @State private var away: Set<UUID> = []
    @State private var asksSeparate = false

    private var isNobodyEating: Bool { household.household?.isEmpty(without: away) == true }

    var body: some View {
        @Bindable var plan = plan
        let today = Day(), now = Date()
        let days = plan.setup.daysShown(from: today)
        let taken = Set(plan.meals.map(\.place))
        let slots = plan.setup.places(from: today, now: now, taken: taken).map { plan.slot($0, leavingOut: away) }
        let many = plan.tooMany(slots), count = slots.count - (many?.left.count ?? 0)
        if !plan.foods.isEmpty { foods }
        Section {
            let hasOthers = (household.household?.members.count ?? 0) > 1
            Group {
                Stepper(value: $plan.setup.days, in: PlanSetup.daysRange) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Days")
                            Text(PlanText.range(days)).font(.footnote).foregroundStyle(Color.inkSecondary)
                        }
                        Spacer(minLength: 8)
                        Text(plan.setup.days, format: .number).fontWeight(.semibold).monospacedDigit()
                    }
                }
                Group {
                    if typeSize.isAccessibilitySize {
                        ForEach(days, id: \.self) { chips($0, taken: taken, today: today, now: now) }
                    } else {
                        grid(days, taken: taken, today: today, now: now)
                    }
                }
                .buttonStyle(.plain)
                if hasOthers { EatersPicker(away: $away) }
            }
            .foregroundStyle(Color.ink)
            // On its own: its sheet would take the colour over, also for its buttons.
            if hasOthers { separately }
            Toggle("Prefer favourites", isOn: $plan.setup.preferFavourites).tint(Color.accentColor).foregroundStyle(Color.ink)
        } footer: {
            if isNobodyEating {
                Label("Pick at least one person.", systemImage: "exclamationmark.circle").foregroundStyle(Color.beet)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Diets and allergies of everyone eating are respected.")
                    if let many { Text(verbatim: PlanText.tooMany(many)).foregroundStyle(Color.ink) }
                }
                .foregroundStyle(Color.inkSecondary)
            }
        }
        .listRowBackground(Color.card)
        Section {
            Button {
                plan.plan(slots, foods: plan.foods)
                onPlan()
            } label: {
                Text(slots.isEmpty ? String(localized: "Pick a meal to plan") : String(localized: "Plan \(count) meals"))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(slots.isEmpty || isNobodyEating || !connectivity.isOnline || plan.isPlanning)
        } footer: {
            if !connectivity.isOnline { Text("Needs internet").frame(maxWidth: .infinity) }
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    }

    /// Opens who has something else, and says who does.
    private var separately: some View {
        let names = (household.household?.members ?? []).filter { member in
            !away.contains(member.userID) && plan.separate.group(of: member.userID)?.meals.isEmpty == false
        }.map { household.household!.shownName(of: $0) }
        let shown = names.isEmpty ? String(localized: "Nobody") : names.formatted(.list(type: .and))
        return Button { asksSeparate = true } label: {
            HStack(spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        Text("Eats separately").foregroundStyle(Color.ink).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(verbatim: shown).foregroundStyle(Color.inkSecondary).lineLimit(1)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Eats separately").foregroundStyle(Color.ink)
                        Text(verbatim: shown).foregroundStyle(Color.inkSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(Color.inkSecondary).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Eats separately")
        .accessibilityValue(Text(verbatim: shown))
        .accessibilityAddTraits(.isButton)
        .sheet(isPresented: $asksSeparate) { EatsSeparatelySheet(away: away) }
    }

    /// What Use soon sent along.
    private var foods: some View {
        Section {
            FlowLayout {
                ForEach(plan.foods, id: \.self) { food in
                    Button { plan.foods.removeAll { $0 == food } } label: {
                        HStack(spacing: 5) {
                            Text(verbatim: food)
                            Image(systemName: "xmark").imageScale(.small)
                        }
                        .modifier(SaffronChip())
                    }
                    .accessibilityLabel("Leave out \(food)")
                }
            }
            .buttonStyle(.plain)
        } header: {
            Text("Cook with")
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    }

    private func grid(_ days: [Day], taken: Set<MealPlace>, today: Day, now: Date) -> some View {
        Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                Color.clear.frame(height: 1).gridCellUnsizedAxes(.vertical)
                ForEach(Meal.planned, id: \.self) { meal in
                    Text(meal.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.inkSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(width: 72)
                }
            }
            .accessibilityHidden(true)
            ForEach(days, id: \.self) { day in
                GridRow {
                    Text(day.shortWeekday).frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
                    ForEach(Meal.planned, id: \.self) { meal in
                        let cell = cell(MealPlace(day: day, meal: meal), taken: taken, today: today, now: now)
                        Button(action: cell.toggle) {
                            Image(systemName: cell.isTaken ? "calendar.circle.fill" : cell.isOn ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 30))
                                .foregroundStyle(cell.isTaken ? Color.herb : cell.isOn ? .accentColor : .inkTertiary)
                                .frame(width: 72, height: 44)
                                .contentShape(Rectangle())
                        }
                        .modifier(cell)
                    }
                }
            }
        }
    }

    /// With very large text, chips instead of columns.
    private func chips(_ day: Day, taken: Set<MealPlace>, today: Day, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(day.weekdayName).accessibilityHidden(true)
            FlowLayout {
                ForEach(Meal.planned, id: \.self) { meal in
                    let cell = cell(MealPlace(day: day, meal: meal), taken: taken, today: today, now: now)
                    Button(action: cell.toggle) { Text(meal.title).modifier(FilledChip(isOn: cell.isOn || cell.isTaken)) }
                        .modifier(cell)
                }
            }
        }
    }

    private func cell(_ place: MealPlace, taken: Set<MealPlace>, today: Day, now: Date) -> MealCell {
        let isTaken = taken.contains(place), isOver = place.day == today && place.meal.isOver(at: now)
        return MealCell(place: place, isOn: plan.setup.has(place) && !isOver && !isTaken, isTaken: isTaken, isOver: isOver) {
            plan.setup.toggle(place)
        }
    }
}

/// How one meal of the grid is, for the eye and for VoiceOver.
private struct MealCell: ViewModifier {
    let place: MealPlace
    let isOn: Bool
    let isTaken: Bool
    let isOver: Bool
    let toggle: () -> Void

    func body(content: Content) -> some View {
        content
            .disabled(isTaken || isOver)
            .opacity(isOver && !isTaken ? 0.35 : 1)
            .accessibilityLabel(Text(verbatim: place.title))
            .accessibilityValue(isTaken ? Text("In the plan") : isOver ? Text("Over") : Text(verbatim: ""))
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A food that goes bad soon.
struct SaffronChip: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.saffron)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .background(Color.saffron.opacity(0.14), in: Capsule())
            .contentShape(Capsule())
    }
}

/// "Change days", over a plan that is there.
struct PlanSetupSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                PlanSetupSections { dismiss() }
            }
            .scrollContentBackground(.hidden)
            .background(Color.paper)
            .navigationTitle("Change days")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.large])
    }
}
