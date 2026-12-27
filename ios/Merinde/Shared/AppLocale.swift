import Foundation

enum AppLocale {
    /// The language the app is shown in ("en" or "ro"), sent with every AI call so the answer matches
    /// ([0006](../../../docs/decisions/0006-app-languages.md)). Not `Locale.current`, which can be a
    /// language the app doesn't have.
    static var language: String {
        Bundle.main.preferredLocalizations.first ?? "en"
    }
}

/// A calendar day, as the backend stores it ("2026-10-30"), without a time or a time zone.
struct Day: Hashable, Comparable, Sendable {
    let year: Int
    let month: Int
    let day: Int

    /// The day `date` falls on where the phone is.
    init(_ date: Date = Date(), calendar: Calendar = .current) {
        let parts = Self.gregorian(calendar.timeZone).dateComponents([.year, .month, .day], from: date)
        year = parts.year!
        month = parts.month!
        day = parts.day!
    }

    init?(_ text: String) {
        let parts = text.split(separator: "-").map { Int($0) }
        guard parts.count == 3, let year = parts[0], let month = parts[1], let day = parts[2],
              (1...12).contains(month), (1...31).contains(day)
        else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    var iso: String { String(format: "%04d-%02d-%02d", year, month, day) }

    /// Noon on that day where the phone is, for formatting and date pickers.
    var date: Date {
        Self.gregorian(.current).date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    func days(since other: Day) -> Int {
        let utc = Self.gregorian(TimeZone(identifier: "UTC")!)
        func start(_ day: Day) -> Date { utc.date(from: DateComponents(year: day.year, month: day.month, day: day.day))! }
        return utc.dateComponents([.day], from: start(other), to: start(self)).day!
    }

    func adding(days: Int) -> Day {
        let calendar = Self.gregorian(.current)
        return Day(calendar.date(byAdding: .day, value: days, to: date)!, calendar: calendar)
    }

    static func < (lhs: Day, rhs: Day) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    private static func gregorian(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }
}

extension Day: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let day = Day(text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a day: \(text)")
        }
        self = day
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(iso)
    }
}
