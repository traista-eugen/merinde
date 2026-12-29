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
    var status = Status.running
    /// Some of its meals were saved, or may have been.
    var mayHaveSaved = false

    /// The same people are left out of all meals of a request, so a day can take more than one.
    init(slots: [MealSlot], preferFavourites: Bool, foods: [String]) {
        self.foods = foods
        asks = slots.map(\.leftOut).uniqued().map { leftOut in
            Ask(request: PlanRequest(
                slots: slots.filter { $0.leftOut == leftOut }, preferFavourites: preferFavourites, wish: Self.wish(for: foods)), call: AICall())
        }
    }

    private static func wish(for foods: [String]) -> String? {
        // As many of them as the server takes.
        (0..<foods.count).reversed().lazy
            .map { String(localized: "Use \(foods.prefix($0 + 1).formatted(.list(type: .and)))") }
            .first { $0.unicodeScalars.count <= RecipeRequest.maxLength }
    }

    /// Asks again for those who were left out. Other words need another call. True when the next request is one of these.
    mutating func countEveryone() -> Bool {
        let next = asks.first?.call
        asks = asks.map { ask in
            guard !ask.request.leftOut.isEmpty else { return ask }
            return Ask(request: PlanRequest(
                slots: ask.request.slots.map { MealSlot($0.place, replaces: $0.replaces) },
                preferFavourites: ask.request.preferFavourites, wish: ask.request.wish), call: AICall())
        }
        return asks.first?.call != next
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
    /// Asked for by a reminder. The tab opens its recipe once both are here.
    var opensMeal: PlannedMeal.ID?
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
    /// Who is in the household now, also those only the server knows yet: a meal's warnings must not miss them. Empty
    /// until that is known.
    @ObservationIgnored var members: () -> Set<UUID> = { [] }
    /// Those who have left it since the app was opened. An older answer may still name them.
    @ObservationIgnored var gone: () -> Set<UUID> = { [] }
    /// Reads the household again. Throws when that isn't possible.
    @ObservationIgnored var reloadMembers: () async throws -> Void = {}
    /// The same, and the recipes' checks when they don't fit everyone's allergies any more.
    @ObservationIgnored var reloadChecks: () async throws -> Void = {}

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
    /// Counts the times someone left the household: whoever was left out before the last one counts again.
    @ObservationIgnored private var leaveCount = 0
    /// The `leaveCount` when each meal was removed, for Undo.
    @ObservationIgnored private var removedAt: [PlannedMeal.ID: Int] = [:]

    private static let setupKey = "plan.setup"

    init(service: any PlanService, store: UserDefaults = .standard) {
        self.service = service
        self.store = store
        setup = store.data(forKey: Self.setupKey).flatMap { try? JSONDecoder().decode(PlanSetup.self, from: $0) } ?? PlanSetup()
    }

    func meal(at place: MealPlace) -> PlannedMeal? { meals.first { $0.place == place } }
    /// Nil where nothing can be planned: the day is over, or the meal is cooked.
    func open(_ place: MealPlace) -> MealPlace? { place.day < Day() || meal(at: place)?.isCooked == true ? nil : place }
    var isPlanning: Bool { job?.isRunning == true }

    /// Without those who have left the household since: if they come back, they count.
    func leftOut(of meal: PlannedMeal) -> Set<UUID> { meal.leftOut.subtracting(gone()) }
    /// Everyone but them, so also who joined since; for a cooked meal, those who were there. Nil for everyone.
    func eaters(of meal: PlannedMeal) -> Set<UUID>? {
        if meal.isCooked, let ate = meal.eaters { return ate }
        return eaters(without: leftOut(of: meal))
    }
    func eaters(without leftOut: Set<UUID>) -> Set<UUID>? { members().without(leftOut) }
    /// Of the recipe as it is now, for those who eat the meal. Nothing for a meal whose recipe isn't here.
    func check(_ dish: PlannedDish, in household: HouseholdInfo?) -> AllergyCheck {
        guard let variant = dish.variant else { return AllergyCheck() }
        return AllergyCheck(variant.current.checks, eaters: eaters(of: dish.meal), in: household)
    }
    /// Its variant, opened as planned.
    func route(to recipe: Recipe.ID, _ variant: RecipeVariant, for meal: PlannedMeal) -> RecipeRoute {
        .planned(recipe, OpenMeal(leavesOut: leftOut(of: meal), servings: meal.servings, of: variant, id: meal.id, place: meal.place))
    }
    func slot(replacing meal: PlannedMeal) -> MealSlot { MealSlot(meal.place, replaces: meal.id, leftOut: leftOut(of: meal)) }
    /// The same slot with who is left out now, while a sheet is open for it. Nobody when its meal isn't there any more.
    func current(_ slot: MealSlot) -> MealSlot {
        MealSlot(slot.place, replaces: slot.replaces, leftOut: meals.first { $0.id == slot.replaces }.map { leftOut(of: $0) } ?? [])
    }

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
            forgetMealToOpen()
        } catch {
            guard !Self.isCancellation(error), generation == resetCount, !order.isOld(number) else { return }
            let message = AIFailure(error) == .offline
                ? String(localized: "Needs internet. Check your connection and try again.")
                : String(localized: "Couldn't load the plan. Try again.")
            if state == .loaded { errorMessage = message } else { state = .failed(message) }
        }
    }

    /// A reminder may be about a meal that isn't in the plan any more. Only a plan that was read can tell: after a failed
    /// load the meal still opens once the next one works.
    private func forgetMealToOpen() {
        if !meals.contains(where: { $0.id == opensMeal }) { opensMeal = nil }
    }

    /// The meal of a tapped reminder, once its recipe is here too.
    func dishToOpen(_ stock: PlanStock) -> PlannedDish? { stock.dishes.first { $0.id == opensMeal && $0.recipe != nil } }

    /// Everyone counts, as in the recipes: those who left if they come back, and the others because the only one who
    /// was eating may have left. The server knows who still is left out of a meal, so the plan has to be read after this.
    func membersLeft() {
        leaveCount += 1
        changeCount += 1
        for index in meals.indices { meals[index].leftOut = [] }
        for index in blocked.indices { blocked[index].away = [] }
        // One that is running does this itself. The old request may still be.
        if !isPlanning, job?.countEveryone() == true { giveUp() }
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

    /// Plans these meals. The rest of the plan stays as it is. The server works out who eats: whoever joins before they
    /// are saved does too.
    func plan(_ slots: [MealSlot], preferFavourites: Bool? = nil, foods: [String] = []) {
        guard !isPlanning, !slots.isEmpty else { return }
        let new = PlanJob(slots: slots, preferFavourites: preferFavourites ?? setup.preferFavourites, foods: foods)
        blocked.removeAll { new.places.contains($0.place) }
        giveUp()
        start(new)
    }

    private func start(_ new: PlanJob) {
        job = new
        job?.status = .running
        let leaves = leaveCount
        task = Task { [weak self] in await self?.run(new, since: leaves) }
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
        let away = meal.away.union(person.map { [$0] } ?? [])
        plan([MealSlot(meal.place, replaces: self.meal(at: meal.place)?.id, leftOut: away)])
    }

    func dismissBlocked(_ place: MealPlace) { blocked.removeAll { $0.place == place } }

    private func run(_ started: PlanJob, since leaves: Int) async {
        let generation = resetCount
        var leaves = leaves
        var outcome = PlanOutcome()
        var job = started
        while !job.asks.isEmpty {
            if leaves != leaveCount {
                leaves = leaveCount
                if job.countEveryone() { giveUp() }
                for index in outcome.result.blocked.indices { outcome.result.blocked[index].away = [] }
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
                outcome.result.blocked += result.blocked.map { meal in
                    var meal = meal
                    meal.away = ask.request.leftOut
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
        let hasLeft = leaves != leaveCount
        blocked += outcome.result.blocked.map { meal in
            var meal = meal
            if hasLeft { meal.away = [] }
            return meal
        }
        if let failure = outcome.failure {
            job.mayHaveSaved = job.mayHaveSaved || failure.mayHaveSaved || !outcome.result.planned.isEmpty
            job.status = .failed(failure)
            let isAnother = hasLeft && job.countEveryone()
            self.job = job
            if isAnother { giveUp() }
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

    enum Saved {
        case all, notAll, failed
        /// Nothing is saved: the question about allergies isn't the one that was shown any more.
        case asks
    }

    /// Puts one saved recipe in the plan, picked by hand. Someone may have joined or added an allergy that this phone
    /// doesn't know of yet, so it reads that first, and saves nothing when it can't. `question` is what to ask before
    /// planning this, if anything, and `seen` what the person has said yes to. `choice` is asked for after reading too:
    /// who just joined gets a serving.
    func set(seen: String?, question: () -> String?, choice: () -> MealChoice) async -> Saved {
        let generation = resetCount
        do { try await reloadChecks() } catch { return .failed }
        guard generation == resetCount else { return .all }
        if let question = question(), question != seen { return .asks }
        return await set([choice()])
    }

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
        // The first time counts: they may be from before someone left, and are removed again after a failure.
        for id in ids where removedAt[id] == nil { removedAt[id] = leaveCount }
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
            let back = gone.filter { meal(at: $0.place) == nil }.map { old in
                var old = old
                old.leftOut = leftOut(ofRemoved: old)
                return old
            }
            meals = (meals + back).sorted { $0.place < $1.place }
            return false
        }
    }

    /// Nobody when someone has left the household since it was removed.
    private func leftOut(ofRemoved meal: PlannedMeal) -> Set<UUID> { removedAt[meal.id] == leaveCount ? leftOut(of: meal) : [] }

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
                return MealChoice(slot: MealSlot(old.place, leftOut: leftOut(ofRemoved: old)), variantID: variant, servings: old.servings ?? 1, timing: old.timing)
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

    /// Nil for anyone, also when who was to cook has left.
    func cook(of meal: PlannedMeal) -> UUID? { meal.timing.cook.flatMap { gone().contains($0) ? nil : $0 } }

    /// When it should be ready, or who cooks. Shows at once. False when it couldn't be saved; it is as before then.
    func setTiming(_ change: TimingChange, _ id: PlannedMeal.ID) async -> Bool {
        guard !change.isEmpty else { return true }
        // Someone else picked another recipe meanwhile, or removed it.
        guard let before = meals.first(where: { $0.id == id })?.timing else { return false }
        let generation = resetCount
        let edit = { (edit: (inout MealTiming) -> Void) in
            self.changeCount += 1
            if let index = self.meals.firstIndex(where: { $0.id == id }) { edit(&self.meals[index].timing) }
        }
        edit { $0.apply(change) }
        do {
            try await service.setTiming(change, id)
            // Again: a refresh may have read the old one meanwhile.
            if generation == resetCount { edit { $0.apply(change) } }
            return true
        } catch {
            guard generation == resetCount else { return true }
            edit {
                if change.ready != nil { $0.ready = before.ready }
                if change.cook != nil { $0.cook = before.cook }
            }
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
        opensMeal = nil
        removedAt = [:]
        isChangingDays = false
        opensSetup = false
    }

    /// For tests: waits until nothing is being planned.
    func wait() async { await task?.value }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
}
