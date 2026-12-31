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
    /// When to start cooking a planned meal.
    var starts = true
}

extension ReminderSettings {
    /// What is kept on the phone may be from before a setting was there.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let usual = ReminderSettings()
        self.init(
            isOn: try values.decodeIfPresent(Bool.self, forKey: .isOn) ?? usual.isOn,
            daysBefore: try values.decodeIfPresent(Int.self, forKey: .daysBefore) ?? usual.daysBefore,
            minutes: try values.decodeIfPresent(Int.self, forKey: .minutes) ?? usual.minutes,
            nudges: try values.decodeIfPresent(Bool.self, forKey: .nudges) ?? usual.nudges,
            nudgeMinutes: try values.decodeIfPresent(Int.self, forKey: .nudgeMinutes) ?? usual.nudgeMinutes,
            starts: try values.decodeIfPresent(Bool.self, forKey: .starts) ?? usual.starts)
    }
}

/// A food in a reminder, kept with it so "Remind me tomorrow" can say it anew.
struct ReminderFood: Codable, Equatable, Sendable {
    let name: String
    let expiresOn: Day
}

struct Reminder: Equatable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case expiry, nudge
        /// Time to start cooking a planned meal.
        case start
        /// A timer in cooking mode has ended.
        case timer

        /// The ones about the pantry are worked out together.
        static let pantry: Set<Kind> = [.expiry, .nudge]
    }

    let kind: Kind
    let day: Day
    let minutes: Int
    let title: String
    let body: String
    var foods: [ReminderFood] = []
    /// The one to start.
    var meal: PlannedMeal.ID?
    /// Comes the evening before a start at night, so there is nothing to put off yet.
    var isEarly = false
    /// Which timer, and when it ends, to the second. The others come at a time of the kitchen clock.
    var timer: String?
    var at: Date?

    /// One for each meal and each timer, and of the others one of each kind a day, so scheduling it again replaces it.
    var id: String { meal.map(Self.startID) ?? timer.map(Self.timerID) ?? "\(kind.rawValue)-\(day.iso)" }
    static func startID(_ meal: PlannedMeal.ID) -> String { "\(Kind.start.rawValue)-\(meal.uuidString)" }
    static func timerID(_ timer: String) -> String { "\(Kind.timer.rawValue)-\(timer)" }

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
        let dated = items.filter { !$0.amount.isOut && $0.expiresOn != nil }

        var reminders: [Reminder] = []
        for offset in 0..<horizon {
            let day = today.adding(days: offset)
            func isAhead(_ minutes: Int) -> Bool { offset > 0 || minutes > passed }
            if settings.isOn, isAhead(settings.minutes) {
                let last = day.adding(days: lookAhead), due = day.adding(days: settings.daysBefore)
                let next = dated.filter { $0.expiresOn! >= day && $0.expiresOn! <= last }
                if next.contains(where: { $0.expiresOn == due }) || (snoozedTo == day && !next.isEmpty) {
                    let foods = next.oncePerFood().map { ReminderFood(name: $0.name, expiresOn: $0.expiresOn!) }
                    reminders.append(.expiry(foods, on: day, minutes: settings.minutes))
                }
            }
            if settings.nudges, isAhead(settings.nudgeMinutes), let plannedDays, !plannedDays.contains(day.adding(days: 1)) {
                let week = dated.filter { $0.expiresOn! > day && $0.expiresOn! <= day.adding(days: 7) }.oncePerFood().count
                reminders.append(Reminder(
                    kind: .nudge, day: day, minutes: settings.nudgeMinutes, title: String(localized: "Nothing planned for tomorrow"),
                    body: ReminderText.nudge(expiring: week)))
            }
        }
        return reminders
    }
}

extension Sequence<PantryItem> {
    /// Each food once, soonest first: a second pack of eggs is a row of its own.
    func oncePerFood() -> [PantryItem] {
        let never = Day("9999-12-31")!
        var products: Set<UUID> = [], names: Set<[String]> = []
        return sorted { ($0.expiresOn ?? never, $0.name) < ($1.expiresOn ?? never, $1.name) }.filter { item in
            let isNewProduct = item.productID.map { products.insert($0).inserted } ?? true
            return names.insert(FoodName.words(item.name)).inserted && isNewProduct
        }
    }
}

extension [ReminderFood] {
    /// Those of another reminder too, each name once with its earliest date.
    func merged(with others: [ReminderFood]) -> [ReminderFood] {
        var names: Set<[String]> = []
        return (self + others).sorted { ($0.expiresOn, $0.name) < ($1.expiresOn, $1.name) }
            .filter { names.insert(FoodName.words($0.name)).inserted }
    }
}

enum ReminderText {
    private static let shownFoods = 3

    /// "Use soon: eggs and dill" / "Tomorrow: eggs. Friday: dill. Tap to plan a meal." Without a verb, which would have
    /// to go with "eggs" as well as with "dill".
    static func expiry(_ foods: [ReminderFood], on day: Day) -> (title: String, body: String) {
        let shown = foods.prefix(shownFoods), more = foods.count - shown.count
        let extra = more > 0 ? [String(localized: "\(more) more")] : []
        let names = shown.map { $0.name.prefix(1).lowercased() + $0.name.dropFirst() }
        let parts = shown.map(\.expiresOn).uniqued().map { date in
            let foods = zip(shown, names).filter { $0.0.expiresOn == date }.map(\.1)
            return "\(when(date, from: day)): \(foods.joined(separator: ", "))"
        }
        let list = (parts + extra.map { $0.prefix(1).localizedUppercase + $0.dropFirst() }).joined(separator: ". ")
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
        case ...0: String(localized: "Today")
        case 1: String(localized: "Tomorrow")
        default: day.weekdayName
        }
    }
}
