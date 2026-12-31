import ActivityKit
import Foundation
import Observation

/// The Live Activities of this app. `SystemActivities` is the real one; tests use a fake.
@MainActor
protocol CookingActivities {
    /// Those that iOS still shows. One that someone swiped away is gone.
    var shown: [ShownActivity] { get }
    /// False when iOS refuses: turned off in Settings, too many, or the app isn't open.
    func start(_ activity: CookingActivity, _ state: CookingActivity.ContentState) -> Bool
    func update(_ id: String, _ state: CookingActivity.ContentState) async
    /// Takes it off the Lock Screen at once.
    func end(_ id: String) async
}

struct ShownActivity: Equatable, Sendable {
    let id: String
    let cooking: Cooking.ID
    /// Ended by iOS, after 8 hours. It shows for up to 4 more, but nothing changes it any more.
    let isOver: Bool
    let state: CookingActivity.ContentState
}

/// Keeps the Live Activity in step with what is being cooked: one, from Start cooking until it is over.
@MainActor
@Observable
final class LiveCooking {
    /// How long iOS lets one run.
    static let limit: TimeInterval = 8 * 3600

    @ObservationIgnored private let activities: any CookingActivities
    /// One at a time, so an older state never lands on top of a newer one.
    @ObservationIgnored private var showing: Task<Void, Never>?

    init(_ activities: any CookingActivities) { self.activities = activities }

    /// Also when nothing changed: that costs nothing.
    func show(_ kitchen: CookingModel) async {
        let task = Task { [previous = showing] in
            await previous?.value
            await bringUpToDate(kitchen)
        }
        showing = task
        await task.value
    }

    /// One of its buttons, or of an alarm's. The step it was shown with may be done by now, or something else be cooking: then
    /// nothing changes, but what it shows catches up.
    func press(_ button: CookingButtons.Button, _ cooking: Cooking.ID, _ kitchen: CookingModel, _ reminders: RemindersModel) async {
        kitchen.wake()
        if kitchen.cooking?.id == cooking {
            switch button {
            case .addMinute(let step): kitchen.addMinute(step)
            // The warnings on the cooking screen weren't seen: they show in full the next time.
            case .done(let step): kitchen.finish(step)
            case .catchUp: break
            }
        }
        await reminders.timersChangedUnseen(kitchen.cooking?.reminders ?? [], now: kitchen.now)
        await show(kitchen)
    }

    /// Nothing is being cooked here any more.
    func end() async {
        let task = Task { [previous = showing] in
            await previous?.value
            for activity in activities.shown { await activities.end(activity.id) }
        }
        showing = task
        await task.value
    }

    private func bringUpToDate(_ kitchen: CookingModel) async {
        let cooking = kitchen.cooking, now = kitchen.now
        var mine: ShownActivity?
        for activity in activities.shown {
            if activity.cooking == cooking?.id, !activity.isOver, mine == nil { mine = activity } else { await activities.end(activity.id) }
        }
        guard let cooking else { return }
        let state = CookingActivity.ContentState(cooking, at: now)
        if let mine {
            if mine.state != state { await activities.update(mine.id, state) }
        } else if cooking.liveSince.map({ now.timeIntervalSince($0) >= Self.limit }) ?? true {
            // Someone who swiped it away doesn't want it back.
            if activities.start(CookingActivity(cooking), state) { kitchen.liveBegan(cooking.id, at: now) }
        }
    }
}

struct SystemActivities: CookingActivities {
    var shown: [ShownActivity] {
        Activity<CookingActivity>.activities.filter { $0.activityState != .dismissed }.map {
            ShownActivity(id: $0.id, cooking: $0.attributes.cooking, isOver: $0.activityState == .ended, state: $0.content.state)
        }
    }

    func start(_ activity: CookingActivity, _ state: CookingActivity.ContentState) -> Bool {
        (try? Activity.request(attributes: activity, content: content(state))) != nil
    }

    func update(_ id: String, _ state: CookingActivity.ContentState) async {
        await Activity<CookingActivity>.activities.first { $0.id == id }?.update(content(state))
    }

    func end(_ id: String) async {
        await Activity<CookingActivity>.activities.first { $0.id == id }?.end(nil, dismissalPolicy: .immediate)
    }

    private func content(_ state: CookingActivity.ContentState) -> ActivityContent<CookingActivity.ContentState> {
        ActivityContent(state: state, staleDate: state.staleAt)
    }
}

// MARK: What it says

extension CookingActivity {
    init(_ cooking: Cooking) {
        self.init(cooking: cooking.id, title: cooking.title, initial: CoverTile.initial(of: cooking.title), cover: cooking.cover ?? 1)
    }
}

extension CookingActivity.ContentState {
    init(_ cooking: Cooking, at now: Date) {
        let all = cooking.isFinished ? [] : cooking.ended(at: now) + cooking.running(at: now)
        let step = cooking.step, number = step + 1, count = cooking.count
        // What to do while the timer that ends last runs, as its step says in the app.
        let alongside = all.lazy.compactMap { cooking.meanwhile($0.step)?.step }.first { cooking.timer(of: $0) == nil }
        self.init(
            timers: all.prefix(2).map { Timer($0, of: cooking) },
            staleAt: cooking.running(at: now).first?.endsAt,
            step: cooking.isFinished ? nil : step,
            place: cooking.isFinished ? String(localized: "All steps are done") : String(localized: "Step \(number) of \(count)"),
            shortPlace: cooking.isFinished ? "✓" : String(localized: "step \(number)/\(count)"),
            name: cooking.isFinished ? nil : cooking.name(of: step),
            ready: CookingText.readyAt(cooking, at: now),
            meanwhile: alongside.map { String(localized: "Meanwhile: \(CookingText.name($0, of: cooking))") },
            addMinute: String(localized: "+1 min"), done: String(localized: "Done"))
    }
}

extension CookingActivity.ContentState.Timer {
    init(_ timer: Cooking.Timer, of cooking: Cooking) {
        let name = CookingText.name(timer.step, of: cooking)
        self.init(
            step: timer.step, name: name, startedAt: timer.endsAt.addingTimeInterval(-timer.length), endsAt: timer.endsAt,
            ended: CookingText.ended(name), check: cooking.times?.steps[timer.step].cookThrough == true ? CookingText.check : nil,
            addMinute: String(localized: "One more minute for \(name)"), done: String(localized: "\(name) is done"))
    }
}
