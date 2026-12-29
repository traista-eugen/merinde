import Foundation

extension Meal {
    var title: String {
        switch self {
        case .breakfast: String(localized: "Breakfast")
        case .lunch: String(localized: "Lunch")
        case .dinner: String(localized: "Dinner")
        case .snack: String(localized: "Snack")
        }
    }
}

extension Day {
    /// "Thursday"
    var weekdayName: String { capitalised(date.formatted(.dateTime.weekday(.wide))) }
    /// "Thu"
    var shortWeekday: String { capitalised(date.formatted(.dateTime.weekday(.abbreviated))) }
    /// "Thu 30 Oct"
    var short: String { capitalised(date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))) }

    private func capitalised(_ text: String) -> String { text.prefix(1).localizedUppercase + text.dropFirst() }
}

extension MealPlace {
    /// "Thursday, dinner"
    var title: String { "\(day.weekdayName), \(meal.title.localizedLowercase)" }
}

enum PlanText {
    /// "Thu 30 Oct – Sat 1 Nov"
    static func range(_ days: [Day]) -> String {
        guard let first = days.first, let last = days.last else { return "" }
        return first == last ? first.short : "\(first.short) – \(last.short)"
    }

    /// From what is already known: "Planning 3 days… spinach and dill first. Nothing with nuts for Mihai."
    static func working(_ job: PlanJob, expiring: [String], people: [AllergyCheck.Person]) -> String {
        let days = Set(job.places.map(\.day)).count
        let start = days > 1 ? String(localized: "Planning \(days) days…") : String(localized: "Planning \(job.slots.count) meals…")
        let foods = (job.foods.isEmpty ? expiring : job.foods).prefix(3).map { $0.prefix(1).lowercased() + $0.dropFirst() }
        let first = foods.isEmpty ? nil : String(localized: "\(foods.formatted(.list(type: .and))) first.")
        let without = people.filter { !$0.allergies.isEmpty }.prefix(2).map { person in
            let names = person.allergies.map(Allergen.shown).formatted(.list(type: .or))
            return person.isYou ? String(localized: "Nothing with \(names) for you.") : String(localized: "Nothing with \(names) for \(person.name).")
        }
        return ([start, first] + without).compactMap { $0 }.joined(separator: " ")
    }
}

extension PlanResult {
    /// "Someone else changed 2 meals. Those stay." Nil when none had to stay.
    var staysText: String? {
        let lines = [
            kept.isEmpty ? nil : String(localized: "Someone else changed \(kept.count) meals. Those stay."),
            cooked.isEmpty ? nil : String(localized: "\(cooked.count) meals are cooked already. Those stay."),
        ].compactMap(\.self)
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }
}

extension AIFailure {
    /// Why planning didn't work out.
    var planExplanation: String {
        switch self {
        case .offline: String(localized: "Needs internet. Check your connection and try again.")
        case .interrupted: String(localized: "The connection dropped. Try again: nothing is done twice.")
        case .unavailable, .changed: String(localized: "Merinde can't plan meals right now. Try again in a moment.")
        case .busy: Self.busyExplanation
        case .unusableAnswer: String(localized: "Merinde couldn't read the plan it got back.")
        case .refused: String(localized: "Merinde couldn't use this request. Change the days and try again.")
        case .signedOut: String(localized: "Your sign-in or household has changed. Sign out and in again.")
        }
    }
}
