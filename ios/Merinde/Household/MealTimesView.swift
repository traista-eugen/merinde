import SwiftUI

/// Household sheet → Usual meal times
/// ([Ready by](../../../docs/design/pantry-plan-list.md#ready-by-sheet-large)).
struct MealTimesView: View {
    @Environment(HouseholdModel.self) private var household
    @Environment(RemindersModel.self) private var reminders
    @Environment(Connectivity.self) private var connectivity

    var body: some View {
        List {
            if let message = household.errorMessage {
                Label(message, systemImage: "exclamationmark.circle").foregroundStyle(Color.beet).listRowBackground(Color.card)
            }
            Section {
                ForEach(Meal.planned, id: \.self, content: row)
            } header: {
                Text("For every meal in the plan, you'll see when to start cooking.")
                    .font(.subheadline)
                    .foregroundStyle(Color.inkSecondary)
                    .textCase(nil)
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Without a time there's no reminder. You can set another time for one meal in the plan.")
                    Text("The times are the same for the whole household, and anyone can change them.")
                }
            }
            .disabled(!connectivity.isOnline)
            .listRowBackground(Color.card)
            Section {
                Toggle(isOn: Binding { reminders.settings.starts } set: { isOn in Task { await reminders.change { $0.starts = isOn } } }) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("When to start").foregroundStyle(Color.ink)
                            Text("On this phone only").font(.footnote).foregroundStyle(Color.inkSecondary)
                        }
                    } icon: {
                        Image(systemName: "bell").foregroundStyle(Color.accentColor)
                    }
                }
                if reminders.missesStarts { StartRemindersOffNote() }
            } header: {
                Text("Reminders")
            }
            .listRowBackground(Color.card)
        }
        .tint(Color.accentColor)
        .scrollContentBackground(.hidden)
        .background(Color.paper)
        .navigationTitle("Usual meal times")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reminders.refresh() }
    }

    private func row(_ meal: Meal) -> some View {
        let time = household.household?.mealTimes[meal]
        return HStack(spacing: 12) {
            Text(meal.title).foregroundStyle(Color.ink).accessibilityHidden(true)
            Spacer(minLength: 0)
            if let time {
                TimePicker(time: Binding { time } set: { set($0, meal) }, label: meal.title).fixedSize()
            } else {
                Text("No set time").foregroundStyle(Color.inkSecondary).accessibilityHidden(true)
            }
            Toggle(isOn: Binding { time != nil } set: { isOn in
                set(isOn ? meal.suggestedTime : nil, meal)
                if isOn { Task { await reminders.timePicked() } }
            }) { Text(meal.title) }
                .labelsHidden()
        }
    }

    private func set(_ time: TimeOfDay?, _ meal: Meal) { Task { await household.setMealTime(time, for: meal) } }
}

extension HouseholdInfo {
    /// "13:00, 19:00"
    var mealTimesSummary: String {
        let times = Meal.planned.compactMap { mealTimes[$0]?.shown }
        return times.isEmpty ? String(localized: "No set time") : times.joined(separator: ", ")
    }
}
