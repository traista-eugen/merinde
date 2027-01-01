import ActivityKit
import Foundation

/// What is cooking, on the Lock Screen and in the Dynamic Island
/// ([Lock Screen and Dynamic Island](../../../../../docs/cooking-times.md#4-lock-screen-and-dynamic-island)). In the app and in its
/// widget extension. The app puts all the texts together, in its own language and from what only it knows: the extension draws them.
struct CookingActivity: ActivityAttributes {
    let cooking: UUID
    let title: String
    let initial: String
    /// 1 to 6, as the recipe's.
    let cover: Int

    /// Under 4 KB, or iOS refuses it: what is on show, never the recipe.
    struct ContentState: Codable, Hashable {
        struct Timer: Codable, Hashable {
            let step: Int
            /// "Roast"
            let name: String
            let startedAt: Date
            let endsAt: Date
            /// "Time's up: Roast"
            let ended: String
            /// "Check that it's cooked through." after meat, fish and eggs.
            let check: String?
            /// "One more minute for Roast"
            let addMinute: String
            /// "Roast is done"
            let done: String
        }

        /// Two at most: what ended and waits for an answer, then what ends next.
        let timers: [Timer]
        /// When the next of them ends.
        let staleAt: Date?
        /// The open step, from 0, for Done. Nil once all are done, and for one whose timer hasn't been started.
        let step: Int?
        /// "Step 3 of 5"
        let place: String
        /// "step 3/5"
        let shortPlace: String
        /// "Mash"
        let name: String?
        /// "Ready at 19:00", as it was the last time the app looked.
        let ready: String?
        /// "Meanwhile: Salad"
        let meanwhile: String?
        let addMinute: String
        let done: String
        /// "Open", instead of Done for a step whose timer hasn't been started.
        let open: String?
    }

    /// A tap that isn't on a button.
    static let link = URL(string: "merinde://cooking")!
}

extension CookingActivity.ContentState {
    /// iOS draws it once more by itself then, as out of date, perhaps a moment ahead of the clock.
    func hasEnded(_ timer: Timer, at now: Date, isStale: Bool) -> Bool {
        timer.endsAt <= now || (isStale && staleAt.map { timer.endsAt <= $0 } == true)
    }
}
