import Foundation

/// A timer that this phone tells about when it ends, also with the app closed
/// ([Cooking mode](../../../../docs/cooking-times.md#3-cooking-mode)).
struct CookingTimer: Equatable, Sendable {
    /// iOS keeps 64 pending notifications per app; food has up to 28 of them and starts 21.
    static let limit = 15

    let id: String
    let cooking: Cooking.ID
    let step: Int
    let endsAt: Date
    let title: String
    let body: String
    /// An alarm has one text, and iOS cuts it after two short lines. So what to check comes first, then the recipe.
    let alarmText: String

    /// Of those that still run, the next ones first.
    static func running(_ timers: [CookingTimer], now: Date) -> [CookingTimer] {
        Array(timers.filter { $0.endsAt > now }.sorted { ($0.endsAt, $0.id) < ($1.endsAt, $1.id) }.prefix(limit))
    }

    var reminder: Reminder {
        Reminder(kind: .timer, day: Day(endsAt), minutes: 0, title: title, body: body, timer: id, at: endsAt)
    }

    /// The same one for the same step of the same cooking, also after the app was closed.
    var alarmID: UUID {
        var bytes = cooking.uuid
        withUnsafeMutableBytes(of: &bytes) { $0.storeBytes(of: ($0.load(fromByteOffset: 12, as: UInt32.self) &+ UInt32(step) &+ 1), toByteOffset: 12, as: UInt32.self) }
        return UUID(uuid: bytes)
    }
}

extension Cooking {
    var reminders: [CookingTimer] {
        timers.map { timer in
            let name = CookingText.name(timer.step, of: self), cookThrough = times?.steps[timer.step].cookThrough == true
            return CookingTimer(
                id: "\(id.uuidString)-\(timer.step)", cooking: id, step: timer.step, endsAt: timer.endsAt, title: CookingText.ended(name),
                body: ([title] + (cookThrough ? [CookingText.check] : [])).joined(separator: ". "),
                alarmText: "\(cookThrough ? CookingText.isCookedThrough(name) : CookingText.ended(name))\n\(title)")
        }
    }
}
