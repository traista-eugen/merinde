import Foundation
import Observation

/// Planning some meals, from the tap until it is done or given up.
struct PlanJob: Equatable, Identifiable {
    enum Status: Equatable {
        case running
        case failed(AIFailure)
    }

    struct Ask: Equatable {
        let request: PlanRequest
        let call: AICall
    }

    let id = UUID()
    /// Those without an answer yet. The same ones again for "Try again", so nothing is planned twice.
    var asks: [Ask]
    let foods: [String]
    /// Who was in the household when it was asked for, or last read for it.
    private(set) var everyone: Set<UUID>
    var status = Status.running
    /// Some of its meals were saved, or may have been.
    var mayHaveSaved = false

    /// The same people eat all meals of a request, so a day can take more than one.
    init(slots: [MealSlot], preferFavourites: Bool, foods: [String], everyone: Set<UUID>) {
        (self.foods, self.everyone) = (foods, everyone)
        asks = slots.map(\.eaters).uniqued().map { eaters in
            Ask(request: PlanRequest(
                slots: slots.filter { $0.eaters == eaters }, preferFavourites: preferFavourites, wish: Self.wish(for: foods)), call: AICall())
        }
    }

    /// Whoever wasn't there when people were chosen counts too, and who has left doesn't.
    mutating func update(everyone now: Set<UUID>) {
        guard !now.isEmpty else { return }
        let new = now.subtracting(everyone)
        everyone = now
        asks = asks.map { ask in
            guard let eaters = ask.request.eaters else { return ask }
            let here = eaters.union(new).still(in: now)
            // The server refuses other people under the same id.
            return here == eaters ? ask : Ask(request: ask.request.with(eaters: here), call: AICall())
        }
    }

    private static func wish(for foods: [String]) -> String? {
        // As many of them as the server takes.
        (0..<foods.count).reversed().lazy
            .map { String(localized: "Use \(foods.prefix($0 + 1).formatted(.list(type: .and)))") }
            .first { $0.unicodeScalars.count <= RecipeRequest.maxLength }
    }

    var slots: [MealSlot] { asks.flatMap(\.request.slots) }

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
    /// Asked for before the plan was there, as by a reminder that opens the app.
    @ObservationIgnored private var opensSetup = false

    var setup: PlanSetup {
        didSet { if setup != oldValue { store.set(try? JSONEncoder().encode(setup), forKey: Self.setupKey) } }
    }

    /// New recipes were saved, or the plan has some this phone doesn't know yet.
    @ObservationIgnored var reloadRecipes: () async -> Void = {}
    @ObservationIgnored var knowsRecipe: (RecipeVariant.ID) -> Bool = { _ in true }
    @ObservationIgnored var onFinished: (PlanOutcome) -> Void = { _ in }
    /// Who is in the household now, also those only the server knows yet: a meal must not lose them. Empty until
    /// that is known.
    @ObservationIgnored var members: () -> Set<UUID> = { [] }
    /// Those who have left it since the app was opened. An older answer may still name them.
    @ObservationIgnored var gone: () -> Set<UUID> = { [] }
    /// Reads the household again. Throws when that isn't possible.
    @ObservationIgnored var reloadMembers: () async throws -> Void = {}

    @ObservationIgnored private let service: any PlanService
    @ObservationIgnored private let store: UserDefaults
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Without an answer yet.
    @ObservationIgnored private var asked: AICall?
    /// Counts sign-outs, so answers that arrive after one are dropped.
    @ObservationIgnored private var resetCount = 0
    /// Counts local changes, so a load that began before one doesn't undo it on screen.
    @ObservationIgnored private var changeCount = 0
    @ObservationIgnored private var order = LoadOrder()

    private static let setupKey = "plan.setup"

    init(service: any PlanService, store: UserDefaults = .standard) {
        self.service = service
        self.store = store
        setup = store.data(forKey: Self.setupKey).flatMap { try? JSONDecoder().decode(PlanSetup.self, from: $0) } ?? PlanSetup()
    }

    func meal(at place: MealPlace) -> PlannedMeal? { meals.first { $0.place == place } }
    var isPlanning: Bool { job?.isRunning == true }

    /// Without those who have left the household since. Nil for everyone.
    func eaters(of meal: PlannedMeal) -> Set<UUID>? { meal.eaters?.still(in: members()) }
    /// Of the recipe as it is now, for those who eat the meal. Nothing for a meal whose recipe isn't here.
    func check(_ dish: PlannedDish, in household: HouseholdInfo?) -> AllergyCheck {
        guard let variant = dish.variant else { return AllergyCheck() }
        return AllergyCheck(variant.current.checks, eaters: eaters(of: dish.meal), in: household)
    }
    func slot(replacing meal: PlannedMeal) -> MealSlot { MealSlot(meal.place, replaces: meal.id, eaters: eaters(of: meal)) }

    /// The days to show, with the meals planned and those being planned.
    var days: [Day] {
        Set(meals.map(\.place.day) + (isPlanning ? job!.places.map(\.day) : [])).sorted()
    }

    /// A failed refresh keeps the plan on screen.
    func load(today: Day = Day()) async {
        let (generation, changes, number) = (resetCount, changeCount, order.next())
        do {
            let latest = try await service.meals(from: today)
            // Someone else planned a new recipe: with it, the meal shows its name at once.
            if generation == resetCount, latest.contains(where: { $0.variantID.map { !knowsRecipe($0) } ?? false }) { await reloadRecipes() }
            if generation == resetCount { await meet(latest.flatMap { $0.eaters ?? [] }) }
            guard generation == resetCount, !order.isOld(number) else { return }
            guard changes == changeCount else { return await load(today: today) }
            order.show(number)
            meals = latest.sorted { $0.place < $1.place }
            state = .loaded
            errorMessage = nil
            if opensSetup { openSetup() }
        } catch {
            guard !Self.isCancellation(error), generation == resetCount, !order.isOld(number) else { return }
            let message = AIFailure(error) == .offline
                ? String(localized: "Needs internet. Check your connection and try again.")
                : String(localized: "Couldn't load the plan. Try again.")
            if state == .loaded { errorMessage = message } else { state = .failed(message) }
        }
    }

    /// So that those who joined aren't taken for people who have left.
    private func meet(_ eaters: [UUID]) async {
        let known = members()
        if !known.isEmpty, !known.isSuperset(of: eaters) { try? await reloadMembers() }
    }

    /// From Use soon: opens the setup with this food to be used.
    func start(with foods: [String]) {
        self.foods = foods
        if state == .loaded { openSetup() } else { opensSetup = true }
    }

    /// An empty plan shows the setup anyway.
    private func openSetup() {
        opensSetup = false
        isChangingDays = !meals.isEmpty
    }

    // MARK: Planning

    /// Plans these meals. The rest of the plan stays as it is. `everyone` is who could be picked, when that isn't
    /// just the household: anyone else counts as new.
    func plan(_ slots: [MealSlot], preferFavourites: Bool? = nil, foods: [String] = [], of everyone: Set<UUID>? = nil) {
        guard !isPlanning, !slots.isEmpty else { return }
        let new = PlanJob(slots: slots, preferFavourites: preferFavourites ?? setup.preferFavourites, foods: foods, everyone: everyone ?? members())
        blocked.removeAll { new.places.contains($0.place) }
        giveUp()
        start(new)
    }

    private func start(_ new: PlanJob) {
        job = new
        job?.status = .running
        task = Task { [weak self] in await self?.run(new) }
    }

    func planAgain(_ meals: [PlannedMeal]) { plan(meals.map(slot(replacing:))) }

    func retry() {
        guard let failed = job, !failed.isRunning else { return }
        // Meals that others planned since stay: the server compares.
        start(failed)
    }

    /// Stops the planning, or puts the failure away. Meals that were saved already show.
    func stop() {
        task?.cancel()
        task = nil
        giveUp()
        job = nil
    }

    private func giveUp() {
        guard let call = asked else { return }
        asked = nil
        // An earlier request of the same job had its answer, but the plan isn't read before the last one has.
        let mayHaveSaved = job?.mayHaveSaved == true
        let generation = resetCount
        Task { [weak self, service] in
            let isSaved = await service.giveUp(call)
            if isSaved || mayHaveSaved, let self, generation == self.resetCount { await self.refresh() }
        }
    }

    /// Tries a meal that broke an allergy again, maybe without someone.
    func planAgain(_ meal: BlockedMeal, leavingOut person: UUID? = nil) {
        let known = members()
        // Its checks may name someone who joined since the household and the recipes were read.
        let here = known.isEmpty ? known : known.union(Set(meal.checks.map(\.userID)).subtracting(gone()))
        let away = meal.away.union(person.map { [$0] } ?? [])
        plan([MealSlot(meal.place, replaces: self.meal(at: meal.place)?.id, eaters: here.without(away))], of: here)
    }

    func dismissBlocked(_ place: MealPlace) { blocked.removeAll { $0.place == place } }

    private func run(_ started: PlanJob) async {
        let generation = resetCount
        var outcome = PlanOutcome()
        var job = started
        while !job.asks.isEmpty {
            do {
                // For everyone, the server knows best who that is.
                if job.asks[0].request.eaters != nil { try await countNewcomers(in: &job) }
                guard generation == resetCount, !Task.isCancelled else { return }
            } catch {
                guard generation == resetCount, !Task.isCancelled else { return }
                outcome.failure = AIFailure(error)
                break
            }
            let ask = job.asks[0]
            asked = ask.call
            do {
                let result = try await service.plan(ask.request, ask.call)
                guard generation == resetCount, !Task.isCancelled else { return }
                asked = nil
                outcome.result.planned += result.planned
                if !result.planned.isEmpty, self.job?.id == job.id { self.job?.mayHaveSaved = true }
                outcome.result.kept += result.kept
                outcome.result.cooked += result.cooked
                let away = ask.request.eaters.map(job.everyone.subtracting) ?? []
                outcome.result.blocked += result.blocked.map { meal in
                    var meal = meal
                    meal.away = away
                    return meal
                }
                job.asks.removeFirst()
            } catch {
                guard generation == resetCount, !Task.isCancelled, !Self.isCancellation(error) else { return }
                let failure = AIFailure(error)
                // Else it isn't running any more, and nothing of it is saved.
                if failure != .interrupted { asked = nil }
                outcome.failure = failure
                break
            }
        }
        if !outcome.result.blocked.isEmpty { await meet(outcome.result.blocked.flatMap(\.eaters)) }
        if outcome.failure?.mayHaveSaved != false || !outcome.result.planned.isEmpty { await refresh() }
        guard generation == resetCount, !Task.isCancelled, self.job?.id == job.id else { return }
        blocked += outcome.result.blocked
        if let failure = outcome.failure {
            job.mayHaveSaved = job.mayHaveSaved || failure.mayHaveSaved || !outcome.result.planned.isEmpty
            job.status = .failed(failure)
            self.job = job
        } else {
            self.job = nil
            foods = []
        }
        onFinished(outcome)
    }

    /// The meals are for chosen people, and someone may have joined whom this phone doesn't know yet: planned
    /// without them, a meal would show no warning for them.
    private func countNewcomers(in job: inout PlanJob) async throws {
        let before = job.asks[0].call
        try await reloadMembers()
        job.update(everyone: members())
        guard job.asks[0].call != before, asked == before else { return }
        // It may still be running from the last try. Stopped first, or both would plan the same meals.
        asked = nil
        let isSaved = await Task { [service] in await service.giveUp(before) }.value
        if isSaved { job.mayHaveSaved = true }
    }

    /// The recipes first, so a planned meal never shows without its recipe.
    private func refresh() async {
        await reloadRecipes()
        await load()
    }

    // MARK: Changing meals by hand

    enum Saved { case all, notAll, failed }

    /// Puts saved recipes in the plan. `notAll` when someone else changed one of the meals meanwhile; theirs stays.
    func set(_ choices: [MealChoice]) async -> Saved {
        let generation = resetCount
        do {
            let done = try await service.set(choices)
            guard generation == resetCount else { return .all }
            changeCount += 1
            blocked.removeAll { done.ids[$0.place] != nil }
            await load()
            return tellWhatStays(of: choices, done) ? .notAll : .all
        } catch {
            return .failed
        }
    }

    /// False when all were saved.
    private func tellWhatStays(of choices: [MealChoice], _ done: SavedChoices) -> Bool {
        let left = choices.map(\.slot.place).filter { done.ids[$0] == nil }
        guard !left.isEmpty else { return false }
        onFinished(PlanOutcome(result: PlanResult(
            kept: left.filter { !done.cooked.contains($0) }, cooked: left.filter { done.cooked.contains($0) })))
        return true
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

    /// Undoes `remove`: the cooked ones are cooked again. False when it has to be tried again, which only does
    /// what is still to do.
    func putBack(_ gone: [PlannedMeal]) async -> Bool {
        let generation = resetCount
        await load()
        guard generation == resetCount else { return true }
        var done = SavedChoices()
        // One without a recipe has nothing to put back.
        let choices = gone.compactMap { old in
            old.variantID.flatMap { variant -> MealChoice? in
                if let there = meal(at: old.place), there.variantID == variant {
                    done.ids[old.place] = there.id
                    return nil
                }
                return MealChoice(slot: MealSlot(old.place, eaters: eaters(of: old)), variantID: variant, servings: old.servings ?? 1)
            }
        }
        do {
            if !choices.isEmpty {
                let saved = try await service.set(choices)
                done.ids.merge(saved.ids) { $1 }
                done.cooked = saved.cooked
            }
            for old in gone where old.isCooked {
                if let id = done.ids[old.place] { try await service.setCooked(true, id) }
            }
            guard generation == resetCount else { return true }
            changeCount += 1
            blocked.removeAll { done.ids[$0.place] != nil }
            await load()
            _ = tellWhatStays(of: choices, done)
            return true
        } catch {
            guard generation == resetCount else { return true }
            changeCount += 1
            await load()
            return false
        }
    }

    /// The planned meal that cooking this now is about.
    func nextToCook(_ variant: RecipeVariant.ID) -> PlannedMeal? { meals.first { $0.variantID == variant && !$0.isCooked } }

    /// The food of a cooked meal isn't needed again. When this throws, the meal shows as it was.
    func setCooked(_ isCooked: Bool, _ id: PlannedMeal.ID) async throws {
        let generation = resetCount, before = meals.first { $0.id == id }?.isCooked
        let show = { (isCooked: Bool) in
            self.changeCount += 1
            if let index = self.meals.firstIndex(where: { $0.id == id }) { self.meals[index].isCooked = isCooked }
        }
        show(isCooked)
        do {
            try await service.setCooked(isCooked, id)
            // Again: a refresh may have read the old one meanwhile.
            if generation == resetCount { show(isCooked) }
        } catch {
            guard generation == resetCount else { return }
            if let before { show(before) }
            throw error
        }
    }

    /// Back to the start when the person signs out.
    func reset() {
        resetCount += 1
        asked = nil
        stop()
        state = .loading
        meals = []
        errorMessage = nil
        blocked = []
        foods = []
        path = []
        isChangingDays = false
        opensSetup = false
    }

    /// For tests: waits until nothing is being planned.
    func wait() async { await task?.value }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
}
