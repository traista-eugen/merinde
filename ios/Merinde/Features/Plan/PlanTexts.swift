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

    /// "Ioana and you", for "The dish for Ioana and you". Those this phone doesn't know yet are "Member". In Romanian "you" is
    /// another word in "Only you", so that asks for it `alone`.
    static func names(_ people: Set<UUID>, in household: HouseholdInfo?, alone: Bool = false) -> String {
        let known = household?.people ?? [], me = household?.currentUserID
        let you = alone ? String(localized: "you (alone)", defaultValue: "you") : String(localized: "you")
        let names = known.filter { people.contains($0.id) }.map { $0.id == me ? you : $0.name }
        let others = people.subtracting(known.map(\.id)).map { _ in String(localized: "Member") }
        return (names + others).formatted(.list(type: .and))
    }

    /// "lunch and dinner", in the order they are eaten.
    static func meals(_ meals: Set<Meal>) -> String { meals.sorted().map(\.title.localizedLowercase).formatted(.list(type: .and)) }

    /// "The wish for Mihai: “with nuts”. You can change it in Eats separately."
    static func wish(_ own: OwnWish, in household: HouseholdInfo?) -> String {
        let wish = own.wish ?? "", shown = wish.count > 80 ? wish.prefix(80) + "…" : wish
        return String(localized: "The wish for \(names(own.people, in: household)): “\(shown)”. You can change it in Eats separately.")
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

extension PlanModel {
    /// What to say when planning is over, with whether it leads to the plan. Nil when the plan on the screen says it all.
    func message(for outcome: PlanOutcome, isShown: Bool) -> (text: String, opensPlan: Bool)? {
        let stays = outcome.result.staysText
        // By hand nothing else is planned, and on the screen the cards say the rest.
        guard !isShown, !outcome.isByHand else { return stays.map { ($0, false) } }
        if outcome.failure == nil, blocked.isEmpty, unplanned.isEmpty, job == nil, let stays { return (stays, false) }
        let state = if !blocked.isEmpty {
            String(localized: "Not all meals are planned: allergy warning")
        } else if outcome.failure != nil, job?.hasPlanned != true {
            String(localized: "Couldn't plan your meals")
        } else if job != nil || !unplanned.isEmpty {
            String(localized: "Not all meals are planned")
        } else {
            String(localized: "Your plan is ready")
        }
        return ([state, stays].compactMap(\.self).joined(separator: ". "), true)
    }
}

extension BlockedMeal {
    /// What was asked for with the dishes that are in the way, as it was sent.
    var wishes: [OwnWish] {
        own.filter { own in own.wish != nil && dishes.contains { !own.people.isDisjoint(with: $0.eaters) } }
    }

    /// Why it isn't planned, dish by dish and each for those who would eat it, and whom to offer "isn't eating" for.
    func found(in household: HouseholdInfo?, name: (String) -> String = Allergen.shown) -> (lines: [String], canStayAway: [AllergyCheck.Person]) {
        var lines: [String] = [], people: [AllergyCheck.Person] = []
        for dish in dishes {
            let check = AllergyCheck(dish.checks, eaters: Set(dish.eaters), in: household, name: name)
            if !check.warnings.isEmpty {
                lines.append(String(localized: "“\(dish.title)” contains \(check.avoid.formatted(.list(type: .and)))."))
                lines += check.warnings.map(\.sentence)
            }
            let unsure = check.uncheckedAllergies.formatted(.list(type: .and))
            if !unsure.isEmpty { lines.append(String(localized: "Merinde can't be sure about “\(dish.title)”: \(unsure).")) }
            people += check.findings.map(\.person).filter { !people.contains($0) }
        }
        // Someone has to be eating.
        let left = (household?.people ?? []).filter { !away.contains($0.id) }
        return (lines, left.count > 1 ? people : [])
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
