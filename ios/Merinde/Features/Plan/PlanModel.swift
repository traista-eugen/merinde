import Foundation
import Observation

/// Planning some meals, from the tap until it is done or given up.
struct PlanJob: Equatable, Identifiable {
    enum Status: Equatable {
        case running
        case failed(AIFailure)
    }

    let id = UUID()
    /// Those still to be planned.
    var slots: [MealSlot]
    let preferFavourites: Bool
    let foods: [String]
    var status = Status.running

    var places: Set<MealPlace> { Set(slots.map(\.place)) }
    var isRunning: Bool { status == .running }
}

/// How planning ended, for the message.
struct PlanOutcome: Equatable {
    var result = PlanResult()
    var failure: AIFailure?
}

/// Owns the household's plan and the meals being planned. It lives as long as the app, so leaving the tab
/// doesn't stop the planning.
@MainActor
@Observable
final class PlanModel {
    enum State: Equatable {
        case loading, loaded
        /// The first load failed; there is nothing to show.
        case failed(String)
    }

    private(set) var state = State.loading
    /// From today on, in the order they are eaten.
    private(set) var meals: [PlannedMeal] = []
    private(set) var errorMessage: String?
    /// One at a time. Stays after a failure, to try again.
    private(set) var job: PlanJob?
    /// Not planned because of an allergy, until they are planned again or dismissed.
    private(set) var blocked: [BlockedMeal] = []
    /// Food the plan has to use, from the Use soon screen.
    var foods: [String] = []
    /// The Plan tab's navigation.
    var path: [RecipeRoute] = []
    /// Shows the setup over a plan that is there already.
    var isChangingDays = false

    var setup: PlanSetup {
        didSet { if setup != oldValue { store.set(try? JSONEncoder().encode(setup), forKey: Self.setupKey) } }
    }

    /// New recipes were saved, or the plan has some this phone doesn't know yet.
    @ObservationIgnored var reloadRecipes: () async -> Void = {}
    @ObservationIgnored var onFinished: (PlanOutcome) -> Void = { _ in }

    @ObservationIgnored private let service: any PlanService
    @ObservationIgnored private let store: UserDefaults
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Counts sign-outs, so answers that arrive after one are dropped.
    @ObservationIgnored private var resetCount = 0
    /// Counts local changes, so a load that began before one doesn't undo it on screen.
    @ObservationIgnored private var changeCount = 0

    private static let setupKey = "plan.setup"

    init(service: any PlanService, store: UserDefaults = .standard) {
        self.service = service
        self.store = store
        setup = store.data(forKey: Self.setupKey).flatMap { try? JSONDecoder().decode(PlanSetup.self, from: $0) } ?? PlanSetup()
    }

    func meal(at place: MealPlace) -> PlannedMeal? { meals.first { $0.place == place } }
    var isPlanning: Bool { job?.isRunning == true }

    /// The days to show, with the meals planned and those being planned.
    var days: [Day] {
        Set(meals.map(\.place.day) + (isPlanning ? job!.places.map(\.day) : [])).sorted()
    }

    /// A failed refresh keeps the plan on screen.
    func load(today: Day = Day()) async {
        let (generation, changes) = (resetCount, changeCount)
        do {
            let latest = try await service.meals(from: today)
            guard generation == resetCount else { return }
            guard changes == changeCount else { return await load(today: today) }
            meals = latest.sorted { $0.place < $1.place }
            state = .loaded
            errorMessage = nil
        } catch {
            guard !Self.isCancellation(error), generation == resetCount else { return }
            let message = AIFailure(error) == .offline
                ? String(localized: "Needs internet. Check your connection and try again.")
                : String(localized: "Couldn't load the plan. Try again.")
            if state == .loaded { errorMessage = message } else { state = .failed(message) }
        }
    }

    /// From Use soon: opens the setup with this food to be used.
    func start(with foods: [String]) {
        self.foods = foods
        isChangingDays = !meals.isEmpty
    }

    // MARK: Planning

    /// Plans these meals. The rest of the plan stays as it is.
    func plan(_ slots: [MealSlot], preferFavourites: Bool? = nil, foods: [String] = []) {
        guard !isPlanning, !slots.isEmpty else { return }
        let new = PlanJob(slots: slots, preferFavourites: preferFavourites ?? setup.preferFavourites, foods: foods)
        blocked.removeAll { new.places.contains($0.place) }
        job = new
        task = Task { [weak self] in await self?.run(new) }
    }

    func planAgain(_ meals: [PlannedMeal]) { plan(meals.map(MealSlot.init(replacing:))) }

    func retry() {
        guard let failed = job, !failed.isRunning else { return }
        // Others may have planned some of them since.
        let slots = failed.slots.filter { meal(at: $0.place)?.id == $0.replaces }
        guard !slots.isEmpty else { return job = nil }
        plan(slots, preferFavourites: failed.preferFavourites, foods: failed.foods)
    }

    /// Stops waiting, or puts the failure away. If the backend was about to save, the meals show at the next refresh.
    func stop() {
        task?.cancel()
        task = nil
        job = nil
    }

    /// Tries a meal that broke an allergy again, maybe for fewer people.
    func planAgain(_ meal: BlockedMeal, eaters: Set<UUID>?) {
        plan([MealSlot(meal.place, replaces: self.meal(at: meal.place)?.id, eaters: eaters)])
    }

    func dismissBlocked(_ place: MealPlace) { blocked.removeAll { $0.place == place } }

    private func run(_ job: PlanJob) async {
        let generation = resetCount
        var outcome = PlanOutcome()
        var left = job.slots
        // The same people eat all meals of a request, so a day can take more than one.
        while let eaters = left.first.map(\.eaters) {
            let slots = left.filter { $0.eaters == eaters }
            let wish = job.foods.isEmpty ? nil : String(localized: "Use \(job.foods.formatted(.list(type: .and)))")
            do {
                let result = try await service.plan(
                    PlanRequest(slots: slots, preferFavourites: job.preferFavourites, wish: wish), today: Day(), language: AppLocale.language)
                guard generation == resetCount, !Task.isCancelled else { return }
                outcome.result.planned += result.planned
                outcome.result.kept += result.kept
                outcome.result.blocked += result.blocked
            } catch {
                guard generation == resetCount, !Task.isCancelled, !Self.isCancellation(error) else { return }
                let failure = AIFailure(error)
                if failure != .offline { await refresh() }
                guard generation == resetCount, !Task.isCancelled else { return }
                // It may have been saved without us hearing of it.
                let open = slots.filter { meal(at: $0.place)?.id == $0.replaces }
                if !open.isEmpty {
                    left = open + left.filter { $0.eaters != eaters }
                    outcome.failure = failure
                    break
                }
            }
            left.removeAll { $0.eaters == eaters }
        }
        if outcome.failure == nil || !outcome.result.planned.isEmpty { await refresh() }
        guard generation == resetCount, !Task.isCancelled, self.job?.id == job.id else { return }
        blocked += outcome.result.blocked
        if let failure = outcome.failure {
            self.job?.slots = left
            self.job?.status = .failed(failure)
        } else {
            self.job = nil
            foods = []
        }
        onFinished(outcome)
    }

    /// The recipes first, so a planned meal never shows without its recipe.
    private func refresh() async {
        await reloadRecipes()
        await load()
    }

    // MARK: Changing meals by hand

    enum Saved { case all, notAll, failed }

    /// Puts saved recipes in the plan. `notAll` when someone else changed one of the meals meanwhile; theirs stays.
    func set(_ choices: [MealChoice], household: UUID) async -> Saved {
        let generation = resetCount
        do {
            let done = try await service.set(choices, household: household)
            guard generation == resetCount else { return .all }
            changeCount += 1
            blocked.removeAll { done.contains($0.place) }
            await load()
            let kept = choices.map(\.slot.place).filter { !done.contains($0) }
            if kept.isEmpty { return .all }
            onFinished(PlanOutcome(result: PlanResult(kept: kept)))
            return .notAll
        } catch {
            return .failed
        }
    }

    /// Takes meals out at once. False when it couldn't be saved; they are back then.
    func remove(_ gone: [PlannedMeal]) async -> Bool {
        let generation = resetCount
        let ids = Set(gone.map(\.id))
        changeCount += 1
        meals.removeAll { ids.contains($0.id) }
        do {
            try await service.remove(Array(ids))
            // A load that began meanwhile may still have had them.
            if generation == resetCount { changeCount += 1 }
            return true
        } catch {
            guard generation == resetCount else { return true }
            changeCount += 1
            meals = (meals + gone.filter { meal(at: $0.place) == nil }).sorted { $0.place < $1.place }
            return false
        }
    }

    /// Marks the next planned meal with this recipe as cooked, so its food isn't needed again. The mark can
    /// be taken back with the meal's id.
    func cooked(_ variant: RecipeVariant.ID) async -> PlannedMeal.ID? {
        guard let meal = meals.first(where: { $0.variantID == variant && !$0.isCooked }) else { return nil }
        await setCooked(true, meal.id)
        return meal.id
    }

    func setCooked(_ isCooked: Bool, _ id: PlannedMeal.ID) async {
        changeCount += 1
        if let index = meals.firstIndex(where: { $0.id == id }) { meals[index].isCooked = isCooked }
        // Best effort: the next refresh shows what was saved.
        try? await service.setCooked(isCooked, id)
        changeCount += 1
    }

    /// Back to the start when the person signs out.
    func reset() {
        resetCount += 1
        stop()
        state = .loading
        meals = []
        errorMessage = nil
        blocked = []
        foods = []
        path = []
        isChangingDays = false
    }

    /// For tests: waits until nothing is being planned.
    func wait() async { await task?.value }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
}
