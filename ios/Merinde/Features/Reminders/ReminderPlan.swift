import Foundation

/// What a member chose, on this phone ([Reminders](../../../../docs/design/pantry-plan-list.md#reminders)).
struct ReminderSettings: Codable, Equatable, Sendable {
    var isOn = true
    /// 1 is the day before food expires.
    var daysBefore = 1
    /// Minutes after midnight.
    var minutes = 18 * 60
    var nudges = true
    var nudgeMinutes = 20 * 60
}

/// A food in a reminder, kept with it so "Remind me tomorrow" can say it anew.
struct ReminderFood: Codable, Equatable, Sendable {
    let name: String
    let expiresOn: Day
}

struct Reminder: Equatable, Sendable {
    enum Kind: String, Sendable { case expiry, nudge }

    let kind: Kind
    let day: Day
    let minutes: Int
    let title: String
    let body: String
    var foods: [ReminderFood] = []

    /// One of each kind a day, so scheduling it again replaces it.
    var id: String { "\(kind.rawValue)-\(day.iso)" }

    static func expiry(_ foods: [ReminderFood], on day: Day, minutes: Int) -> Reminder {
        let text = ReminderText.expiry(foods, on: day)
        return Reminder(kind: .expiry, day: day, minutes: minutes, title: text.title, body: text.body, foods: foods)
    }
}

/// Works out the notifications of the next two weeks from the pantry. The phone schedules them itself, and
/// again whenever the pantry changes.
enum ReminderPlan {
    /// iOS keeps 64 pending notifications per app; this is at most 28.
    static let horizon = 14
    /// A reminder also lists what goes bad right after.
    static let lookAhead = 2

    /// `plannedDays` is nil while nobody knows what is planned.
    static func make(
        _ items: [PantryItem], settings: ReminderSettings, snoozedTo: Day? = nil, plannedDays: Set<Day>?, now: Date = Date(),
        calendar: Calendar = .current
    ) -> [Reminder] {
        let today = Day(now, calendar: calendar)
        let time = calendar.dateComponents([.hour, .minute], from: now)
        let passed = time.hour! * 60 + time.minute!
        let dated = items.filter { !$0.amount.isOut }.compactMap { item in
            item.expiresOn.map { ReminderFood(name: item.name, expiresOn: $0) }
        }.sorted { ($0.expiresOn, $0.name) < ($1.expiresOn, $1.name) }

        var reminders: [Reminder] = []
        for offset in 0..<horizon {
            let day = today.adding(days: offset)
            func isAhead(_ minutes: Int) -> Bool { offset > 0 || minutes > passed }
            if settings.isOn, isAhead(settings.minutes) {
                let last = day.adding(days: lookAhead), due = day.adding(days: settings.daysBefore)
                let foods = dated.filter { $0.expiresOn >= day && $0.expiresOn <= last }
                if foods.contains(where: { $0.expiresOn == due }) || (snoozedTo == day && !foods.isEmpty) {
                    reminders.append(.expiry(foods, on: day, minutes: settings.minutes))
                }
            }
            if settings.nudges, isAhead(settings.nudgeMinutes), let plannedDays, !plannedDays.contains(day.adding(days: 1)) {
                let week = dated.filter { $0.expiresOn > day && $0.expiresOn <= day.adding(days: 7) }.count
                reminders.append(Reminder(
                    kind: .nudge, day: day, minutes: settings.nudgeMinutes, title: String(localized: "Nothing planned for tomorrow"),
                    body: ReminderText.nudge(expiring: week)))
            }
        }
        return reminders
    }
}

enum ReminderText {
    private static let shownFoods = 3

    /// "Use soon: spinach and dill" / "Spinach expires tomorrow, dill on Friday. Tap to plan a meal with them."
    static func expiry(_ foods: [ReminderFood], on day: Day) -> (title: String, body: String) {
        let shown = foods.prefix(shownFoods), more = foods.count - shown.count
        let extra = more > 0 ? [String(localized: "\(more) more")] : []
        let names = shown.map { $0.name.prefix(1).lowercased() + $0.name.dropFirst() }
        let parts = zip(shown, names).enumerated().map { index, food in
            let when = when(food.0.expiresOn, from: day)
            return index == 0 ? String(localized: "\(food.0.name) expires \(when)") : "\(food.1) \(when)"
        }
        let list = (parts + extra).joined(separator: ", ")
        return (
            String(localized: "Use soon: \((names + extra).formatted(.list(type: .and)))"), String(localized: "\(list). Tap to plan a meal.")
        )
    }

    static func nudge(expiring count: Int) -> String {
        let question = String(localized: "Plan the next few days?")
        return count > 0 ? "\(question) \(String(localized: "\(count) foods in the pantry expire this week."))" : question
    }

    private static func when(_ day: Day, from today: Day) -> String {
        switch day.days(since: today) {
        case ...0: String(localized: "today")
        case 1: String(localized: "tomorrow")
        default: String(localized: "on \(day.date.formatted(.dateTime.weekday(.wide)))")
        }
    }
}
