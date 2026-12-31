import Foundation

/// A timer that this phone tells about when it ends, also with the app closed
/// ([Cooking mode](../../../../docs/cooking-times.md#3-cooking-mode)).
struct CookingTimer: Equatable, Sendable {
    /// iOS keeps 64 pending notifications per app; food has up to 28 of them and starts 21.
    static let limit = 15

    let id: String
    let endsAt: Date
    let title: String
    let body: String

    /// Of those that still run, the next ones first.
    static func reminders(_ timers: [CookingTimer], now: Date) -> [Reminder] {
        timers.filter { $0.endsAt > now }.sorted { ($0.endsAt, $0.id) < ($1.endsAt, $1.id) }.prefix(limit).map {
            Reminder(kind: .timer, day: Day($0.endsAt), minutes: 0, title: $0.title, body: $0.body, timer: $0.id, at: $0.endsAt)
        }
    }
}

extension Cooking {
    var reminders: [CookingTimer] {
        timers.map { timer in
            let check = times?.steps[timer.step].cookThrough == true ? [CookingText.check] : []
            return CookingTimer(
                id: "\(id.uuidString)-\(timer.step)", endsAt: timer.endsAt, title: CookingText.ended(CookingText.name(timer.step, of: self)),
                body: ([title] + check).joined(separator: ". "))
        }
    }
}
