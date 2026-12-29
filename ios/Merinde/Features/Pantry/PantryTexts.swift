import SwiftUI

extension StockLevel {
    var title: String {
        switch self {
        case .have: String(localized: "Have")
        case .low: String(localized: "Low")
        case .out: String(localized: "Out")
        }
    }

    var color: Color {
        switch self {
        case .have: .herb
        case .low: .saffron
        case .out: .beet
        }
    }
}

extension PantryAction {
    var title: String {
        switch self {
        case .add: String(localized: "Add")
        case .used: String(localized: "Used up")
        case .thrownAway: String(localized: "Thrown away")
        case .set: String(localized: "New amount")
        }
    }

    var symbol: String {
        switch self {
        case .add: "plus"
        case .used: "checkmark"
        case .thrownAway: "trash"
        case .set: "pencil"
        }
    }

    var color: Color {
        switch self {
        case .add: .accentColor
        case .used: .herb
        case .thrownAway: .beet
        case .set: .saffron
        }
    }
}

extension PantryEvent.Reason {
    var title: String {
        switch self {
        case .bought: String(localized: "Added")
        case .cooked: String(localized: "Cooked")
        case .used: String(localized: "Used")
        case .thrownAway: String(localized: "Thrown away")
        case .corrected: String(localized: "Corrected")
        }
    }
}

extension PantryUnit {
    var title: String { self == .pc ? String(localized: "pieces") : rawValue }
}

extension PantryAmount {
    var text: String {
        switch self {
        case .quantity where isUnreadable: String(localized: "No amount")
        case .quantity(let value, let unit): Amount.text(value, unit.rawValue) ?? ""
        case .level(let level): level.title
        }
    }

    var spoken: String {
        switch self {
        case .quantity where isUnreadable: String(localized: "No amount")
        case .quantity(let value, let unit): Amount.spoken(value, unit.rawValue) ?? ""
        case .level(let level): level.title
        }
    }
}

extension PantrySection {
    var title: String {
        switch self {
        case .useSoon: String(localized: "Use soon")
        case .thisWeek: String(localized: "This week")
        case .later: String(localized: "Later")
        case .staples: String(localized: "Staples")
        case .out: String(localized: "Out")
        }
    }
}

/// When something goes bad, the way people say it: "Tomorrow", "5 days", "~3 weeks", "12 Nov".
enum Expiry {
    static func text(_ day: Day, isEstimated: Bool, today: Day = Day()) -> String {
        let text = plainText(day, isEstimated: isEstimated, today: today)
        return isEstimated && day >= today ? "~\(text)" : text
    }

    /// For VoiceOver, which reads "~" badly or not at all.
    static func spoken(_ day: Day, isEstimated: Bool, today: Day = Day()) -> String {
        let text = plainText(day, isEstimated: isEstimated, today: today)
        return isEstimated ? String(localized: "\(text), estimated") : text
    }

    static func color(_ day: Day, today: Day = Day()) -> Color {
        let days = day.days(since: today)
        return days < 0 ? .beet : days <= 2 ? .saffron : .inkSecondary
    }

    /// A guess weeks away gets no exact date, which would look more certain than it is.
    private static func plainText(_ day: Day, isEstimated: Bool, today: Day) -> String {
        let days = day.days(since: today)
        switch days {
        case ..<0: return String(localized: "Expired")
        case 0: return String(localized: "Today")
        case 1: return String(localized: "Tomorrow")
        case ..<14: return String(localized: "\(days) days")
        case _ where !isEstimated:
            let format = Date.FormatStyle.dateTime.day().month(.abbreviated)
            return day.date.formatted(day.year == today.year ? format : format.year())
        case ..<60: return String(localized: "\(rounded(days, 7)) weeks")
        case ..<345: return String(localized: "\(rounded(days, 30)) months")
        default: return String(localized: "\(rounded(days, 365)) years")
        }
    }

    private static func rounded(_ days: Int, _ length: Int) -> Int {
        max(1, Int((Double(days) / Double(length)).rounded()))
    }
}

/// The expiry pill of a pantry row.
struct ExpiryPill: View {
    let day: Day
    let isEstimated: Bool

    var body: some View {
        Pill(text: Expiry.text(day, isEstimated: isEstimated), color: Expiry.color(day))
            .accessibilityLabel(Expiry.spoken(day, isEstimated: isEstimated))
    }
}
