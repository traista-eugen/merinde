import Foundation

/// A time on the kitchen clock, without a day or a time zone, as the backend stores it ("19:00").
struct TimeOfDay: Hashable, Comparable, Sendable {
    /// After midnight.
    let minutes: Int

    init(minutes: Int) { self.minutes = minutes }

    init(_ date: Date, calendar: Calendar = .current) {
        minutes = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
    }

    init?(_ text: String) {
        let parts = text.split(separator: ":").map { Int($0) }
        guard parts.count >= 2, let hour = parts[0], let minute = parts[1], (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        minutes = hour * 60 + minute
    }

    /// For the backend.
    var text: String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }

    /// "19:00", or "7:00 PM" where the phone says it so. Not from today's date: some days don't have every time.
    var shown: String {
        Date(timeIntervalSinceReferenceDate: Double(minutes * 60)).formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: .gmt))
    }

    /// The moment this is on that day. One that the clocks skip that night is as much later.
    func on(_ day: Day, calendar: Calendar = .current) -> Date {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: minutes / 60, minute: minutes % 60))!
    }

    static func < (lhs: TimeOfDay, rhs: TimeOfDay) -> Bool { lhs.minutes < rhs.minutes }
}

extension TimeOfDay: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let time = TimeOfDay(text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a time: \(text)")
        }
        self = time
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }
}

/// When a planned meal should be ready ([Ready by](../../../../docs/cooking-times.md#2-ready-by)).
enum ReadyTime: Hashable, Sendable {
    /// The household's usual time for that meal, if it has one.
    case usual
    case at(TimeOfDay)
    /// Not even the usual one.
    case never
}

/// The time of a planned meal, and who cooks it.
struct MealTiming: Equatable, Sendable {
    var ready = ReadyTime.usual
    /// Nil is anyone: every phone of the household gets the reminder.
    var cook: UUID?
}

/// A change to it. Nil stays as it is, so it doesn't undo what someone else just picked.
struct TimingChange: Equatable, Sendable {
    var ready: ReadyTime?
    var cook: UUID?

    var isEmpty: Bool { ready == nil && cook == nil }
}

extension MealTiming {
    mutating func apply(_ change: TimingChange) {
        ready = change.ready ?? ready
        cook = change.cook ?? cook
    }
}

extension Meal {
    /// What the time wheel starts with when there is no usual time.
    var suggestedTime: TimeOfDay {
        switch self {
        case .breakfast: TimeOfDay(minutes: 8 * 60)
        case .lunch: TimeOfDay(minutes: 13 * 60)
        case .snack: TimeOfDay(minutes: 16 * 60)
        case .dinner: TimeOfDay(minutes: 19 * 60)
        }
    }
}

extension ReadyTime {
    func time(usual: TimeOfDay?) -> TimeOfDay? {
        switch self {
        case .usual: usual
        case .at(let time): time
        case .never: nil
        }
    }
}

extension TimingChange {
    /// Only what is different.
    init(from old: MealTiming, to new: MealTiming) {
        self.init(ready: new.ready == old.ready ? nil : new.ready, cook: new.cook == old.cook ? nil : new.cook)
    }
}

/// What is picked in the Ready by sheet. The rest is as for the meal it is about, or the one a recipe takes the place of.
struct TimingDraft: Equatable {
    enum Choice { case usual, other, never }

    /// Each nil until one is picked.
    var choice: Choice?
    var time: TimeOfDay?
    var cook: UUID?

    func choice(for planned: MealTiming?, usual: TimeOfDay?) -> Choice {
        let known: Choice = switch planned?.ready {
        case .at: .other
        case .never: .never
        case .usual, nil: .usual
        }
        let shown = choice ?? known
        return shown == .usual && usual == nil ? .other : shown
    }

    /// Of the time wheel.
    func time(for planned: MealTiming?, _ meal: Meal, usual: TimeOfDay?) -> TimeOfDay {
        if let time { return time }
        if case .at(let time) = planned?.ready { return time }
        return usual ?? meal.suggestedTime
    }

    func ready(for planned: MealTiming?, _ meal: Meal, usual: TimeOfDay?) -> ReadyTime {
        switch choice(for: planned, usual: usual) {
        case .usual: .usual
        case .other: .at(time(for: planned, meal, usual: usual))
        case .never: .never
        }
    }

    /// Whoever sets the time, until someone is picked.
    func cook(for planned: MealTiming?, in household: HouseholdInfo?) -> UUID? {
        let known = cook ?? planned?.cook
        return household?.members.contains { $0.userID == known } == true ? known : household?.currentUserID
    }
}

/// When to start cooking, so that a meal is ready in time.
struct CookingStart: Equatable, Sendable {
    /// The times of a recipe are estimates, and people cook at different speeds.
    static let spare = 10
    /// The reminder for a start at night comes at this time of the evening before.
    static let evening = TimeOfDay(minutes: 20 * 60)
    private static let nightBegins = TimeOfDay(minutes: 22 * 60), nightEnds = TimeOfDay(minutes: 7 * 60)

    let start: Date
    let ready: Date
    /// What the recipe takes, without the minutes to spare.
    let minutes: Int
    /// The recipe has no step times, so its total may leave something out.
    let isAbout: Bool

    /// Counted back in real minutes: the night the clocks change, an hour of the kitchen clock isn't one.
    init(_ time: TimeOfDay, on day: Day, _ version: RecipeVersion, calendar: Calendar = .current) {
        ready = time.on(day, calendar: calendar)
        minutes = version.totalMinutes
        start = ready.addingTimeInterval(-Double(minutes + Self.spare) * 60)
        isAbout = version.times == nil
    }

    /// Nobody can start then any more. The whole minute still counts.
    func isTooLate(at now: Date) -> Bool { now.timeIntervalSince(start) >= 60 }

    /// When it would be ready if someone starts now. With the minutes to spare too: else, just after the start, it
    /// would be ready before the time that can't be kept any more.
    func readyIfStarted(at now: Date) -> Date { now.addingTimeInterval(ready.timeIntervalSince(start)) }

    /// The 20:00 before a start between 22:00 and 7:00, when nobody wants to be woken. Nil by day.
    func eveningBefore(calendar: Calendar = .current) -> Date? { Self.eveningBefore(start, calendar: calendar) }

    static func eveningBefore(_ start: Date, calendar: Calendar = .current) -> Date? {
        let time = TimeOfDay(start, calendar: calendar), day = Day(start, calendar: calendar)
        if time >= nightBegins { return evening.on(day, calendar: calendar) }
        return time < nightEnds ? evening.on(day.adding(days: -1), calendar: calendar) : nil
    }

    /// When the reminder comes, and whether that is the evening before. Nil when it is too late for one, or when the
    /// evening's has come: `told` is the start it was for. A start that was moved or set since still gets its own.
    func reminder(after now: Date, told: Date? = nil, calendar: Calendar = .current) -> (at: Date, isEarly: Bool)? {
        if let evening = eveningBefore(calendar: calendar) {
            if evening > now { return (evening, true) }
            if told == start { return nil }
        }
        return start > now ? (start, false) : nil
    }
}

enum ReadyByText {
    /// "19:00"
    static func time(_ date: Date, calendar: Calendar = .current) -> String { TimeOfDay(date, calendar: calendar).shown }

    /// As in a sentence: "joi", not "Joi".
    private static func weekday(_ day: Day, _ width: Date.FormatStyle.Symbol.Weekday) -> String { day.date.formatted(.dateTime.weekday(width)) }

    /// On a planned meal: "Start 17:10 · ready 19:00", with the day when it is an earlier one.
    static func row(_ start: CookingStart, on day: Day) -> String {
        let first = Day(start.start), ready = time(start.ready)
        let when = [first == day ? nil : weekday(first, .abbreviated), time(start.start)].compactMap { $0 }.joined(separator: " ")
        return start.isAbout ? String(localized: "Start about \(when) · ready \(ready)") : String(localized: "Start \(when) · ready \(ready)")
    }

    /// "Start at 17:10", "Start Thursday at 21:00"
    static func sentence(_ start: CookingStart, on day: Day) -> String {
        let first = Day(start.start), time = time(start.start)
        guard first != day else { return start.isAbout ? String(localized: "Start at about \(time)") : String(localized: "Start at \(time)") }
        let name = weekday(first, .wide)
        return start.isAbout ? String(localized: "Start \(name) at about \(time)") : String(localized: "Start \(name) at \(time)")
    }

    /// "It takes 1 h 40 min; you work for 25 min of it. Plus 10 minutes to spare."
    static func duration(_ version: RecipeVersion, _ duration: (Int) -> String = Amount.minutes) -> String {
        let total = duration(version.totalMinutes)
        guard let times = version.times else { return String(localized: "It takes about \(total). Plus \(CookingStart.spare) minutes to spare.") }
        return String(localized: "It takes \(total); you work for \(duration(times.handsOnMinutes)) of it. Plus \(CookingStart.spare) minutes to spare.")
    }

    /// When the start is at night and the reminder can still come before.
    static func night(_ start: CookingStart, now: Date = Date()) -> String? {
        guard let reminder = start.reminder(after: now), reminder.isEarly else { return nil }
        let time = time(reminder.at)
        return Day(reminder.at) == Day(start.start)
            ? String(localized: "The reminder comes at \(time) that evening.") : String(localized: "The reminder comes at \(time) the evening before.")
    }

    /// "If you start now, it's ready at 19:40", with the day when that is another one.
    static func startingNow(_ start: CookingStart, now: Date = Date()) -> String {
        let ready = start.readyIfStarted(at: now), day = Day(ready)
        return day == Day(now)
            ? String(localized: "If you start now, it's ready at \(time(ready))")
            : String(localized: "If you start now, it's ready \(weekday(day, .wide)) at \(time(ready))")
    }
}
