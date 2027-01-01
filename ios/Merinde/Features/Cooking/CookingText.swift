import Foundation

/// What cooking mode says ([Cooking screens](../../../../docs/design/cooking.md)). Put together from what the app knows about a
/// step: its short name, minutes and number.
enum CookingText {
    /// "Roast", else "Step 2".
    static func name(_ step: Int, of cooking: Cooking) -> String { cooking.name(of: step) ?? self.step(step) }
    static func step(_ step: Int) -> String { String(localized: "Step \(step + 1)") }
    static func ended(_ name: String) -> String { String(localized: "Time's up: \(name)") }
    /// "Cooked through? Roast", where there is no room for the sentence.
    static func isCookedThrough(_ name: String) -> String { String(localized: "Cooked through? \(name)") }
    static var check: String { String(localized: "Check that it's cooked through.") }

    /// "Ready at 19:00", with the day when that is another one, or "Ready at about 18:40" without a time to keep. "Ready at
    /// 19:10 · 10 min late".
    static func ready(_ cooking: Cooking, at now: Date, _ duration: (Int) -> String = Amount.minutes) -> String? {
        guard let ready = cooking.ready(at: now) else { return nil }
        let time = time(ready, from: now)
        guard cooking.readyBy != nil else { return String(localized: "Ready at about \(time)") }
        let text = String(localized: "Ready at \(time)")
        return cooking.minutesLate(at: now).map { String(localized: "\(text) · \(duration($0)) late") } ?? text
    }

    /// "Ready at 19:00", also when that is late.
    static func readyAt(_ cooking: Cooking, at now: Date) -> String? {
        guard !cooking.isFinished, let ready = cooking.ready(at: now) else { return nil }
        let time = time(ready, from: now)
        return cooking.readyBy == nil ? String(localized: "Ready at about \(time)") : String(localized: "Ready at \(time)")
    }

    /// "19:00", or "Fri 10:00" on another day.
    static func time(_ date: Date, from now: Date) -> String {
        let time = ReadyByText.time(date)
        return Day(date) == Day(now) ? time : "\(date.formatted(.dateTime.weekday(.abbreviated))) \(time)"
    }

    /// "58:20", "1:18:20"
    static func left(_ seconds: Int) -> String {
        Duration.seconds(seconds).formatted(seconds < 3600 ? .time(pattern: .minuteSecond) : .time(pattern: .hourMinuteSecond))
    }

    /// For VoiceOver: "Roast, 58 minutes left".
    static func spokenLeft(_ name: String, _ seconds: Int) -> String {
        String(localized: "\(name), \(Amount.spokenMinutes((seconds + 59) / 60)) left")
    }

    /// In the bar: what ended first, else the timer that ends next, else the step.
    static func aside(
        _ cooking: Cooking, at now: Date, saveFailed: Bool = false, _ left: (String, Int) -> String = { "\($0) \(CookingText.left($1))" }
    ) -> String {
        if cooking.isFinished { return saveFailed ? String(localized: "Couldn't save it") : String(localized: "All steps are done") }
        if let ended = cooking.ended(at: now).first { return self.ended(name(ended.step, of: cooking)) }
        if let next = cooking.running(at: now).first { return left(name(next.step, of: cooking), next.secondsLeft(at: now)) }
        let place = String(localized: "Step \(cooking.step + 1) of \(cooking.count)")
        return cooking.name(of: cooking.step).map { "\(place) · \($0)" } ?? place
    }

    /// "You were cooking Chicken ciorbă on Wednesday, December 30."
    static func leftSince(_ title: String, _ since: Date) -> String {
        String(localized: "You were cooking \(title) on \(since.formatted(.dateTime.weekday(.wide).day().month(.wide))).")
    }

    static func milestone(_ milestone: Cooking.Milestone, of cooking: Cooking) -> String {
        let name = name(milestone.step, of: cooking)
        return milestone.minutesLeft == 0 ? ended(name) : spokenLeft(name, milestone.minutesLeft * 60)
    }

    /// "15 min · start by 18:35"
    static func meanwhile(_ minutes: Int, startBy: Date, now: Date, _ duration: (Int) -> String = Amount.minutes) -> String {
        startBy.timeIntervalSince(now) < 60
            ? String(localized: "\(duration(minutes)) · start now")
            : String(localized: "\(duration(minutes)) · start by \(time(startBy, from: now))")
    }

    /// "of 3 tbsp": other steps use it too.
    static func amount(_ amount: Cooking.StepAmount, _ text: (Double?, String?) -> String? = Amount.text) -> String? {
        text(amount.ingredient.quantity, amount.ingredient.unit).map { amount.isShared ? String(localized: "of \($0)") : $0 }
    }

    /// Under the amounts.
    static func servings(_ cooking: Cooking) -> String {
        let written = cooking.content.servings, cooked = cooking.servings
        guard written != cooked else { return String(localized: "Amounts for \(cooked) servings. The screen stays on.") }
        return String(localized: "These amounts are for \(cooked) servings.") + " " + String(localized: "Amounts and times in the text are for \(written).")
    }
}
