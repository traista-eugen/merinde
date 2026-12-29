import SwiftUI

/// Household sheet → You → Expiry reminders
/// ([Reminders](../../../../docs/design/pantry-plan-list.md#reminders)).
struct ReminderSettingsView: View {
    @Environment(RemindersModel.self) private var reminders
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            if reminders.permission == .denied, reminders.settings.isOn || reminders.settings.nudges {
                Section {
                    Label("Notifications are off for Merinde, so nothing will show.", systemImage: "bell.slash")
                        .foregroundStyle(Color.beet)
                    Button("Open Settings") { openURL(URL(string: UIApplication.openNotificationSettingsURLString)!) }
                }
                .listRowBackground(Color.card)
            }
            if reminders.permission == .notAsked, reminders.settings.isOn || reminders.settings.nudges {
                Section {
                    Label("Merinde can't remind you yet", systemImage: "bell.badge").foregroundStyle(Color.saffron)
                    Button("Allow notifications") { Task { await reminders.askIfNeeded() } }
                }
                .listRowBackground(Color.card)
            }
            Section {
                Toggle("Remind me before food expires", isOn: setting(\.isOn))
                if reminders.settings.isOn {
                    Picker("When", selection: setting(\.daysBefore)) {
                        Text("The day before").tag(1)
                        Text("2 days before").tag(2)
                    }
                    time(\.minutes)
                }
            } footer: {
                Text("One notification a day, listing everything that expires next. Tap it to cook with them.")
            }
            .listRowBackground(Color.card)
            Section {
                Toggle("Evening nudge to plan", isOn: setting(\.nudges))
                if reminders.settings.nudges { time(\.nudgeMinutes) }
            } footer: {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Only when nothing is planned for tomorrow.")
                    Text("These settings are just for you, on this iPhone. Everyone in the household chooses their own.")
                }
            }
            .listRowBackground(Color.card)
        }
        .tint(Color.accentColor)
        .scrollContentBackground(.hidden)
        .background(Color.paper)
        .navigationTitle("Expiry reminders")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reminders.refresh() }
    }

    private func setting<Value>(_ path: WritableKeyPath<ReminderSettings, Value>) -> Binding<Value> {
        Binding { reminders.settings[keyPath: path] } set: { value in
            Task { await reminders.change { $0[keyPath: path] = value } }
        }
    }

    private func time(_ path: WritableKeyPath<ReminderSettings, Int>) -> some View {
        let minutes = setting(path)
        let calendar = Calendar.current
        return DatePicker(
            "Time",
            selection: Binding { ReminderSettings.date(minutes.wrappedValue) } set: { date in
                minutes.wrappedValue = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
            }, displayedComponents: .hourAndMinute)
    }
}

extension ReminderSettings {
    static func date(_ minutes: Int) -> Date {
        Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
    }

    /// "Day before, 18:00"
    var summary: String {
        guard isOn else { return String(localized: "Off") }
        let time = Self.date(minutes).formatted(date: .omitted, time: .shortened)
        return daysBefore == 1 ? String(localized: "Day before, \(time)") : String(localized: "2 days before, \(time)")
    }
}
