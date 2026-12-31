import Foundation
import Observation

/// What someone wants to eat a day, typed by themselves ([rules](../../../../docs/portions.md#5-your-calorie-goal)). Only they
/// ever see it: it is never written to the phone, a log or a notification.
struct CalorieGoal: Equatable, Sendable {
    /// How much of the day each meal is, in whole percent. Together 100.
    struct Shares: Equatable, Sendable {
        static let total = 100

        private var percent: [Meal: Int] = [.breakfast: 25, .lunch: 35, .dinner: 30, .snack: 10]

        subscript(meal: Meal) -> Int {
            get { percent[meal] ?? 0 }
            set { percent[meal] = min(max(newValue, 0), Self.total) }
        }

        var together: Int { Meal.allCases.map { self[$0] }.reduce(0, +) }
        var isWhole: Bool { together == Self.total }
    }

    static let range = 1_200...4_500
    static let step = 50
    /// Which text of `CalorieConsentView` someone agrees to now. It changes when what the text says does.
    static let consentVersion = "1"

    var kcal: Int
    var shares = Shares()
    /// The text they agreed to, sent every time.
    var consentVersion = Self.consentVersion

    func kcal(for meal: Meal) -> Double { Double(kcal * shares[meal]) / 100 }

    /// How many servings of a dish are that much, worked out as the server does. `fits` says whether it is, or stops at ½
    /// or 2. Nil for a dish without calories: then the portion set by hand counts.
    func part(of meal: Meal, perServing kcal: Double) -> (size: Double, fits: Bool)? {
        guard kcal > 0 else { return nil }
        let size = (self.kcal(for: meal) / kcal / Portions.step).rounded() * Portions.step
        return (min(max(size, Portions.range.lowerBound), Portions.range.upperBound), Portions.range.contains(size))
    }
}

/// What someone takes of a dish as long as they don't take more or less, and whether that comes to the meal's share of their
/// goal. The server works it out the same way.
struct WorkedOutPart: Equatable {
    let size: Double
    let fits: Bool

    /// Nil for a cooked dish: the server keeps what it was then, and that may be from another goal or portion than today's.
    init?(of dish: PlannedMeal, _ nutrition: RecipeNutrition?, portion: Double?, goal: CalorieGoal?) {
        guard !dish.isCooked else { return nil }
        let byGoal = goal.flatMap { goal in nutrition?.perServing.flatMap { goal.part(of: dish.place.meal, perServing: $0.kcal) } }
        (size, fits) = byGoal ?? (portion ?? 1, true)
    }
}

/// The number as it is typed. The app never puts one there that nobody chose.
struct CalorieField: Equatable {
    var typed = ""
    /// What was typed isn't possible, and why.
    private(set) var problem: String?

    /// The goal as it is stored. Not while someone types: an answer may be about the number before.
    mutating func show(_ goal: CalorieGoal?, isTyping: Bool = false) {
        guard !isTyping else { return }
        typed = goal.map { NutritionText.number(Double($0.kcal), to: 1) } ?? ""
        problem = nil
    }

    /// What to save once they are done typing. Nil when that is nothing: it is as stored, isn't possible, or the goal is
    /// being deleted.
    mutating func commit(_ goal: CalorieGoal?, isDeleting: Bool = false) -> CalorieGoal? {
        guard !isDeleting, let kcal = Int(typed.filter(\.isNumber)) else {
            show(goal)
            return nil
        }
        problem = kcal < CalorieGoal.range.lowerBound ? CalorieGoalModel.tooLow
            : kcal > CalorieGoal.range.upperBound ? String(localized: "At most 4,500 kcal.") : nil
        return problem == nil ? change(goal, to: kcal) : nil
    }

    /// From 1,730 to 1,750 or 1,700.
    mutating func step(_ goal: CalorieGoal, up: Bool) -> CalorieGoal? {
        let step = CalorieGoal.step, even = up ? (goal.kcal / step + 1) * step : (goal.kcal - 1) / step * step
        return change(goal, to: min(max(even, CalorieGoal.range.lowerBound), CalorieGoal.range.upperBound))
    }

    private mutating func change(_ goal: CalorieGoal?, to kcal: Int) -> CalorieGoal? {
        problem = nil
        var next = goal ?? CalorieGoal(kcal: kcal)
        next.kcal = kcal
        guard next != goal else {
            show(goal)
            return nil
        }
        return next
    }
}

/// The goal on the server. It belongs to the person, and needs no household.
protocol CalorieGoalService: Sendable {
    /// Nil without one.
    func goal() async throws -> CalorieGoal?
    func save(_ goal: CalorieGoal) async throws -> CalorieGoal
    func delete() async throws
}

/// ([addresses](../../../../docs/api.md#your-calorie-goal))
struct APICalorieGoalService: CalorieGoalService {
    let client: APIClient

    private struct Reply: Decodable {
        let goal: Row?
    }

    private struct Row: Decodable {
        let kcal: Int
        let shares: [Meal: Int]
        let consent_version: String

        var goal: CalorieGoal {
            var goal = CalorieGoal(kcal: kcal, consentVersion: consent_version)
            for meal in Meal.allCases { goal.shares[meal] = shares[meal] ?? 0 }
            return goal
        }
    }

    private struct Body: Encodable {
        let kcal: Int
        let shares: [Meal: Int]
        let consent_version: String
    }

    func goal() async throws -> CalorieGoal? {
        let reply: Reply = try await client.call(.get, "v1/me/calorie-goal")
        return reply.goal?.goal
    }

    func save(_ goal: CalorieGoal) async throws -> CalorieGoal {
        let shares = Dictionary(uniqueKeysWithValues: Meal.allCases.map { ($0, goal.shares[$0]) })
        let reply: Reply = try await client.call(
            .put, "v1/me/calorie-goal", body: Body(kcal: goal.kcal, shares: shares, consent_version: goal.consentVersion))
        guard let saved = reply.goal?.goal else { throw APIError.unreadable }
        return saved
    }

    func delete() async throws { try await client.run(.delete, "v1/me/calorie-goal") }
}

/// Owns the person's own goal, in memory only.
@MainActor
@Observable
final class CalorieGoalModel {
    /// Nil without one, and as long as nobody knows: then the app shows what it does without a goal.
    private(set) var goal: CalorieGoal?
    /// Whether it was read, so that nil means there is none.
    private(set) var isKnown = false
    private(set) var isSaving = false
    /// From the moment it is to go until it is gone, or stays.
    private(set) var isDeleting = false
    /// Next to what was tapped.
    private(set) var errorMessage: String?

    /// The parts in the plan are others now.
    @ObservationIgnored var onChanged: () async -> Void = {}

    @ObservationIgnored private let service: any CalorieGoalService
    /// Counts sign-outs, so an answer that arrives after one never shows someone the goal of another.
    @ObservationIgnored private var resetCount = 0
    /// Counts changes made here, so a load that began before one doesn't undo it on screen.
    @ObservationIgnored private var changeCount = 0
    @ObservationIgnored private var order = LoadOrder()
    /// Wanted, and not on the server yet. The inner nil is no goal.
    @ObservationIgnored private var wanted: CalorieGoal??
    @ObservationIgnored private var saving: Task<Bool, Never>?

    init(service: any CalorieGoalService) { self.service = service }

    /// A failed one keeps what is known.
    func load() async {
        let (generation, changes, number) = (resetCount, changeCount, order.next())
        do {
            let latest = try await service.goal()
            guard generation == resetCount, changes == changeCount, !order.isOld(number) else { return }
            order.show(number)
            (goal, isKnown, errorMessage) = (latest, true, nil)
        } catch {
            guard generation == resetCount, !isKnown, !(error is CancellationError) else { return }
            errorMessage = AIFailure(error) == .offline
                ? String(localized: "Needs internet. Check your connection and try again.")
                : String(localized: "Couldn't load it. Try again.")
        }
    }

    /// Shows at once. Quick taps are saved one after the other, the latest last. If saving fails, it is as stored again and
    /// says so. Nothing is saved once the goal is to be deleted: that would bring it back.
    func save(_ goal: CalorieGoal) async -> Bool {
        guard !isDeleting else { return false }
        return await store(goal)
    }

    /// Off, and gone from the server: true only then. It stays when that fails, and can be changed again.
    func delete() async -> Bool {
        isDeleting = true
        return await store(nil)
    }

    /// One request at a time, so that a goal which is being saved can't come after its deletion. Everyone waits for the last.
    private func store(_ next: CalorieGoal?) async -> Bool {
        let generation = resetCount, before = goal
        wanted = .some(next)
        changeCount += 1
        errorMessage = nil
        // Gone only once it is.
        if let next { goal = next }
        if let saving { return await saving.value }
        isSaving = true
        let task = Task {
            let (isDone, hasChanged) = await self.send(before, generation)
            // Only now that it doesn't count as saving any more: this waits for the plan, and what is tapped or deleted
            // meanwhile has to be sent by itself.
            if hasChanged { await self.onChanged() }
            return isDone
        }
        saving = task
        return await task.value
    }

    /// What is wanted, until nothing else is. `hasChanged` is also true when only an earlier change could be saved. After
    /// signing out nobody knows what became of it, so it isn't done.
    private func send(_ before: CalorieGoal?, _ generation: Int) async -> (isDone: Bool, hasChanged: Bool) {
        defer { if generation == resetCount { (saving, isSaving, isDeleting) = (nil, false, false) } }
        var stored = before, hasChanged = false
        while generation == resetCount, case .some(let next) = wanted {
            wanted = nil
            do {
                if let next { stored = try await service.save(next) } else {
                    try await service.delete()
                    stored = nil
                }
                guard generation == resetCount else { return (false, false) }
                (changeCount, hasChanged) = (changeCount + 1, true)
                if case .none = wanted { (goal, isKnown) = (stored, true) }
            } catch {
                guard generation == resetCount else { return (false, false) }
                // Its answer may only be lost, so the goal still has to go.
                if next != nil, isDeleting { continue }
                wanted = nil
                changeCount += 1
                goal = stored
                errorMessage = Self.message(error, deleting: next == nil)
                return (false, hasChanged)
            }
        }
        return (generation == resetCount, hasChanged)
    }

    private static func message(_ error: Error, deleting: Bool) -> String {
        if error.isRefusal(.goalTooLow) { return tooLow }
        if AIFailure(error) == .offline { return String(localized: "Needs internet. Check your connection and try again.") }
        return deleting
            ? String(localized: "Your goal wasn't deleted. Try again.") : String(localized: "Your last change wasn't saved. Try again.")
    }

    nonisolated static var tooLow: String { String(localized: "For less than 1,200 kcal, follow a doctor's plan.") }

    func clearError() { errorMessage = nil }

    /// Nothing of it stays when the person signs out.
    func reset() {
        resetCount += 1
        changeCount += 1
        (wanted, saving) = (nil, nil)
        (goal, isKnown, errorMessage) = (nil, false, nil)
        (isSaving, isDeleting) = (false, false)
    }
}
