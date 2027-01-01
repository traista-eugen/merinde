import Foundation

/// A recipe that is being cooked on this phone, as it was when cooking began
/// ([Cooking mode](../../../../docs/cooking-times.md#3-cooking-mode)). A timer is the moment it ends, and everything about
/// time is worked out from the clock that is passed in: nothing here counts. Steps are places in the recipe, from 0.
///
/// An update of the app reads what the one before wrote, perhaps with a pot on the stove: whatever is added here or in the
/// types inside has to be optional (`testAFileOfTheFirstVersionIsRead`).
struct Cooking: Codable, Equatable, Identifiable, Sendable {
    struct Timer: Codable, Hashable, Sendable {
        let step: Int
        fileprivate(set) var endsAt: Date
        /// In seconds, for how full its ring is.
        fileprivate(set) var length: TimeInterval

        func hasEnded(at now: Date) -> Bool { endsAt <= now }
        /// Whole seconds, so it says 0:00 only when it has ended.
        func secondsLeft(at now: Date) -> Int { max(0, Int(endsAt.timeIntervalSince(now).rounded(.up))) }
        /// What is left of it, 0 to 1.
        func share(at now: Date) -> Double { length > 0 ? min(1, max(0, endsAt.timeIntervalSince(now) / length)) : 0 }
    }

    /// What the allergy check said when it was last known for this version, and for whom.
    struct Safety: Codable, Equatable, Sendable {
        var checks: [MemberCheck] = []
        /// Everyone's allergies then. One that is newer wasn't checked.
        var allergies: [UUID: [String]] = [:]
        /// Who isn't eating, and whom of them the plan left out.
        var away: Set<UUID> = []
        var awayInPlan: Set<UUID> = []
        /// Of the other dishes of the meal.
        var apart: [KeepApart] = []
        /// The warnings that were there in full when a step was finished.
        var seen: Set<String> = []
    }

    /// The planned dish it was opened from.
    struct Meal: Codable, Equatable, Sendable {
        let id: PlannedMeal.ID
        let place: MealPlace
        /// Those an own dish is for, nil for the shared one.
        var people: Set<UUID>?
    }

    let id: UUID
    /// One person's, in the household whose recipe it is.
    let user: UUID
    let household: UUID
    let recipe: Recipe.ID
    let variant: RecipeVariant.ID
    let version: RecipeVersion.ID
    let title: String
    /// As written.
    let content: RecipeContent
    private(set) var times: RecipeTimes?
    let servings: Int
    let meal: Meal?
    /// The day it was begun from Recipes. Nil when it was opened for a meal.
    let fromRecipes: Day?
    /// When it should be ready, if it has a time.
    let readyBy: Date?
    var safety: Safety

    /// The one that is open. It isn't done, as long as any isn't.
    private(set) var step = 0
    private(set) var done: Set<Int> = []
    /// At most one for each step, in no order.
    private(set) var timers: [Timer] = []
    /// When each step was opened first.
    private var begun: [Int: Date] = [:]
    private(set) var finishedAt: Date?
    /// When something was last done, a step or a timer. Nil in files from before it was written down.
    private var touchedAt: Date?
    var saidItIsSilent = false
    /// Since when it is closed, to use the rest of the app while it goes on. Nil in files from before it could be.
    var asideSince: Date?
    /// When its Live Activity began, so one that someone swiped away doesn't come back.
    var liveSince: Date?
    /// The recipe's cover colour, for the Lock Screen.
    var cover: Int?
    /// What was picked and sent at the end, until it is known that it was saved.
    var kept: CookedModel.Kept?

    init(
        id: UUID = UUID(), user: UUID, household: UUID, recipe: Recipe.ID, variant: RecipeVariant.ID, version: RecipeVersion.ID,
        title: String, content: RecipeContent, times: RecipeTimes?, servings: Int, meal: Meal? = nil, fromRecipes: Day? = nil, readyBy: Date? = nil,
        safety: Safety = Safety(), now: Date
    ) {
        (self.id, self.user, self.household, self.recipe, self.variant, self.version) = (id, user, household, recipe, variant, version)
        (self.title, self.content, self.servings, self.meal, self.safety) = (title, content, servings, meal, safety)
        (self.fromRecipes, self.readyBy) = (fromRecipes, readyBy)
        self.times = times?.steps.count == content.steps.count ? times : nil
        (begun[0], touchedAt) = (now, now)
        if content.steps.isEmpty { finishedAt = now }
    }
}

// MARK: Steps

extension Cooking {
    var count: Int { content.steps.count }
    var isFinished: Bool { finishedAt != nil }
    /// What "Cooked it" marks.
    var target: CookedTarget { meal.map(CookedTarget.dish) ?? fromRecipes.map(CookedTarget.recipe) ?? .nothing }

    /// "Roast". Nil when nobody named it.
    func name(of step: Int) -> String? {
        times?.steps[step].name.map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The step each one is done alongside, by the server's rule: the nearest before it that isn't alongside another itself,
    /// and that runs on its own. Anything else counts as none, or the cook would be in two places at once.
    var parents: [Int?] {
        guard let steps = times?.steps else { return Array(repeating: nil, count: count) }
        var main: Int?
        return steps.enumerated().map { index, step in
            if let main, steps[main].handsOff, step.during == main + 1 { return main }
            main = index
            return nil
        }
    }

    func timer(of step: Int) -> Timer? { timers.first { $0.step == step } }

    /// Whether it can be begun. One alongside another: once that one's timer runs, or it is done, and those alongside it
    /// before are. The others wait for all before them.
    func isOpen(_ step: Int) -> Bool {
        guard (0..<count).contains(step), !done.contains(step) else { return false }
        let parents = parents
        guard let parent = parents[step] else { return (0..<step).allSatisfy(done.contains) }
        return (timer(of: parent) != nil || done.contains(parent))
            && (parent..<step).allSatisfy { parents[$0] != parent || done.contains($0) }
    }

    /// Also one whose timer runs or has ended, even if the step it is alongside has been stopped since.
    func canOpen(_ step: Int) -> Bool { isOpen(step) || timer(of: step) != nil }

    /// Those that can be looked at, in order: done, or possible now.
    var visible: [Int] { (0..<count).filter { done.contains($0) || $0 == step || canOpen($0) } }

    /// Those alongside a step that are still to do, in order.
    func alongside(_ step: Int) -> [Int] {
        let parents = parents
        return (0..<count).filter { parents[$0] == step && !done.contains($0) }
    }

    /// What can be done while a step's timer runs, and the latest moment to begin so that all of it is done by then.
    func meanwhile(_ step: Int) -> (step: Int, startBy: Date)? {
        let left = alongside(step)
        guard let timer = timer(of: step), let first = left.first, let times else { return nil }
        return (first, timer.endsAt.addingTimeInterval(-Double(left.map { times.steps[$0].minutes }.reduce(0, +)) * 60))
    }

    mutating func open(_ step: Int, at now: Date) {
        guard canOpen(step) else { return }
        self.step = step
        // Only looking, also the first time: a swipe does it.
        if begun[step] == nil { (touchedAt, begun[step]) = (lastDone, now) }
    }

    /// The last thing the cook did: began, finished a step, or something with a timer. Opening a step isn't one.
    var lastDone: Date { [touchedAt, finishedAt].compactMap { $0 }.max() ?? begun.values.max() ?? .distantPast }

    /// The last thing that happened to it. A timer that ended is one too.
    func lastTouched(at now: Date) -> Date { ended(at: now).map(\.endsAt).reduce(lastDone, max) }

    /// The cook says that it is the one on the stove.
    mutating func goOn(at now: Date) { touchedAt = now }

    /// Ends its timer too. After a step done alongside comes the next one alongside, else the one whose timer runs. When
    /// another step is open, that one stays.
    mutating func finish(_ step: Int, at now: Date) {
        guard canOpen(step) else { return }
        touchedAt = now
        done.insert(step)
        timers.removeAll { $0.step == step }
        guard done.count < count else { return finishedAt = now }
        guard step == self.step else { return }
        // The one whose timer runs comes before the others that are left.
        self.step = parents[step].flatMap { alongside($0).first(where: isOpen) } ?? firstLeft
        if begun[self.step] == nil { begun[self.step] = now }
    }

    /// The first that isn't done can always be begun.
    private var firstLeft: Int { (0..<count).first { !done.contains($0) } ?? step }

    /// Added to this very version meanwhile. What is done stays done.
    mutating func add(_ times: RecipeTimes) {
        guard self.times == nil, times.steps.count == count else { return }
        self.times = times
    }
}

// MARK: Timers

extension Cooking {
    /// Only a step that runs on its own has one.
    func canStartTimer(_ step: Int) -> Bool { isOpen(step) && times?.steps[step].handsOff == true && timer(of: step) == nil }

    mutating func startTimer(_ step: Int, at now: Date) {
        guard canStartTimer(step), let times else { return }
        let length = Double(times.steps[step].minutes) * 60
        touchedAt = now
        timers.append(Timer(step: step, endsAt: Self.whole(now.addingTimeInterval(length)), length: length))
    }

    /// From now, when it has ended.
    mutating func addMinute(_ step: Int, at now: Date) {
        guard let index = timers.firstIndex(where: { $0.step == step }) else { return }
        touchedAt = now
        timers[index].length = timers[index].hasEnded(at: now) ? 60 : timers[index].length + 60
        timers[index].endsAt = Self.whole(max(timers[index].endsAt, now).addingTimeInterval(60))
    }

    /// To the second, as notifications are: so all timers tick together, and the app and the notification say the same. Down,
    /// so 10 minutes begin at 10:00 and not at 10:01.
    private static func whole(_ date: Date) -> Date { Date(timeIntervalSinceReferenceDate: date.timeIntervalSinceReferenceDate.rounded(.down)) }

    /// Back to not started. What is done alongside it has to wait again.
    mutating func stopTimer(_ step: Int, at now: Date) {
        guard timer(of: step) != nil else { return }
        touchedAt = now
        timers.removeAll { $0.step == step }
        if !isOpen(self.step) { self.step = isOpen(step) ? step : firstLeft }
    }

    func ended(at now: Date) -> [Timer] { byEnd.filter { $0.hasEnded(at: now) } }
    /// The one that ends next first.
    func running(at now: Date) -> [Timer] { byEnd.filter { !$0.hasEnded(at: now) } }
    private var byEnd: [Timer] { timers.sorted { ($0.endsAt, $0.step) < ($1.endsAt, $1.step) } }

    /// What VoiceOver says about a timer without being asked.
    struct Milestone: Equatable, Sendable {
        let step: Int
        let at: Date
        /// 5, 1, or 0 at the end.
        let minutesLeft: Int
    }

    /// The next ones after `now`: more than one when timers end together. Not the moment a timer starts.
    func nextMilestones(after now: Date) -> [Milestone] {
        let all = timers.flatMap { timer in
            [5, 1, 0].filter { Double($0 * 60) < timer.length }.map {
                Milestone(step: timer.step, at: timer.endsAt.addingTimeInterval(-Double($0 * 60)), minutesLeft: $0)
            }
        }
        let next = all.map(\.at).filter { $0 > now }.min()
        return all.filter { $0.at == next }.sorted { $0.step < $1.step }
    }
}

// MARK: When it is ready

extension Cooking {
    /// When the last step ends if the cook goes on now, to the minute. The step that is open has been going on since it was
    /// opened; one that runs on its own hasn't begun without its timer. Nil when nobody knows how long the steps take.
    func ready(at now: Date) -> Date? {
        if let finishedAt { return finishedAt }
        guard let times else { return nil }
        let parents = parents
        var starts = Array(repeating: now, count: count), busy = starts, last = now
        for index in 0..<count where !done.contains(index) {
            let start = parents[index].map { max(starts[$0], busy[$0]) } ?? last
            let step = times.steps[index], length = Double(step.minutes) * 60
            let end: Date
            if let timer = timer(of: index) {
                end = max(timer.endsAt, now)
            } else if index == self.step, !step.handsOff, let begun = begun[index] {
                end = start.addingTimeInterval(length - min(length, max(0, now.timeIntervalSince(begun))))
            } else {
                end = start.addingTimeInterval(length)
            }
            starts[index] = start
            if let parent = parents[index] { busy[parent] = end }
            last = max(last, end)
        }
        return Date(timeIntervalSinceReferenceDate: (last.timeIntervalSinceReferenceDate / 60).rounded(.up) * 60)
    }

    /// How many minutes after the meal's time that is. Nil when it is in time, or when there is none.
    func minutesLate(at now: Date) -> Int? {
        guard let readyBy, let ready = ready(at: now) else { return nil }
        let late = Int((ready.timeIntervalSince(readyBy) / 60).rounded())
        return late > 0 ? late : nil
    }
}

// MARK: Amounts

extension Cooking {
    /// What a step uses of one ingredient, for the servings that are cooked.
    struct StepAmount: Equatable, Sendable {
        /// Its place in the recipe.
        let index: Int
        let ingredient: Ingredient
        /// Other steps use it too, and only the text says how much goes in when: the amount is all of it.
        let isShared: Bool
    }

    /// In the order of the recipe. All of them when nobody knows what a step uses.
    func amounts(of step: Int) -> [StepAmount] {
        let ingredients = content.scaled(to: servings).ingredients
        let uses = times?.steps.map { Set($0.uses.map { $0 - 1 }) } ?? []
        guard uses.contains(where: { !$0.isDisjoint(with: ingredients.indices) }) else {
            return ingredients.enumerated().map { StepAmount(index: $0.offset, ingredient: $0.element, isShared: false) }
        }
        return ingredients.indices.filter(uses[step].contains).map { index in
            StepAmount(index: index, ingredient: ingredients[index], isShared: uses.filter { $0.contains(index) }.count > 1)
        }
    }
}

extension Cooking.Meal {
    init(_ dish: PlannedMeal) { self.init(id: dish.id, place: dish.place, people: dish.forPeople) }
}
