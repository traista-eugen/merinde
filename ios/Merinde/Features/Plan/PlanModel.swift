import Foundation
import Observation

/// Planning some meals, from the tap until it is done or given up.
struct PlanJob: Equatable, Identifiable {
    enum Status: Equatable {
        case running
        case failed(AIFailure)
    }

    struct Ask: Equatable {
        fileprivate(set) var request: PlanRequest
        let call: AICall
        /// What the wish is made of.
        var foods: [String] = []
        /// Sent, and without an answer: the server may still be working on it, or have saved it.
        var isOpen = false
        /// The AI won't do this one, so it isn't asked for again.
        var isRefused = false
        /// Of these the plan has other dishes by now: they were saved and only the answer got lost, or someone else planned
        /// them. The request itself stays as it was, so asked again it gives the answer that got lost.
        fileprivate(set) var settled: Set<MealPlace> = []

        /// What is still to be planned.
        var slots: [MealSlot] { request.slots.filter { !settled.contains($0.place) } }

        /// Other words need another call.
        fileprivate func with(_ slots: [MealSlot]) -> Ask {
            Ask(request: PlanRequest(
                slots: slots, preferFavourites: request.preferFavourites, wish: request.wish, replaced: request.replaced), call: AICall(), foods: foods)
        }
    }

    /// The rest of one that failed. It waits while other meals are planned, and can be tried again after them.
    struct Waiting: Equatable {
        var asks: [Ask]
        let failure: AIFailure
    }

    /// About as many as the AI finishes in time ([measured](../../../../docs/ai-models.md#task--model)).
    static let dishesPerRequest = 8
    /// The server takes no more in one request.
    static let daysPerRequest = 7

    let id = UUID()
    /// Those without an answer yet, one after the other. The same ones again for "Try again", so nothing is planned twice.
    var asks: [Ask]
    var status = Status.running
    /// Some of its meals were saved, or may have been.
    var mayHaveSaved = false
    /// Some were for sure.
    var hasPlanned = false
    /// Not one of its meals.
    private(set) var waiting: Waiting?

    /// Food the next request has to use.
    var foods: [String] { asks.first?.foods ?? [] }

    /// The same people are left out of all meals of a request, so a day can take more than one. The first days come first.
    /// `replaced` are the recipes that all of this takes out of the plan. The server sees only those that are still in it, so
    /// later requests name them too.
    init(slots: [MealSlot], for members: Set<UUID>, preferFavourites: Bool, foods: [String], replaced: [RecipeVariant.ID] = []) {
        var asks = slots.map(\.leftOut).uniqued().flatMap { leftOut in
            Self.parts(slots.filter { $0.leftOut == leftOut }, for: members).enumerated().map { index, part in
                // It is to be used soon, so in the first days. The later ones would only plan it again.
                let foods = index == 0 ? foods : []
                return Ask(request: PlanRequest(slots: part, preferFavourites: preferFavourites, wish: Self.wish(for: foods)), call: AICall(), foods: foods)
            }
        }
        if asks.count > 1 {
            for index in asks.indices { asks[index].request.replaced = Array(replaced.uniqued().prefix(PlanRequest.maxReplaced)) }
        }
        self.asks = asks.enumerated().sorted { ($0.element.firstDay, $0.offset) < ($1.element.firstDay, $1.offset) }.map(\.element)
    }

    /// Whole days, so that each request knows all dishes of a day. A day with more dishes than that goes alone.
    static func parts(_ slots: [MealSlot], for members: Set<UUID>) -> [[MealSlot]] {
        var parts: [[MealSlot]] = [], dishes = 0, days = 0
        let meals = Dictionary(grouping: slots, by: \.place.day)
        for day in meals.keys.sorted() {
            let count = meals[day]!.reduce(0) { $0 + $1.dishes(for: members) }
            if parts.isEmpty || dishes + count > dishesPerRequest || days == daysPerRequest {
                parts.append([])
                (dishes, days) = (0, 0)
            }
            parts[parts.count - 1] += meals[day]!
            dishes += count
            days += 1
        }
        return parts
    }

    private static func wish(for foods: [String]) -> String? {
        // As many of them as the server takes.
        (0..<foods.count).reversed().lazy
            .map { String(localized: "Use \(foods.prefix($0 + 1).formatted(.list(type: .and)))") }
            .first { $0.unicodeScalars.count <= RecipeRequest.maxLength }
    }

    /// Asks again for those who were left out. Who has an own dish keeps it. Returns the calls that aren't needed any more.
    mutating func countEveryone() -> [AICall] { Self.countEveryone(&asks) + countEveryoneWaiting() }

    /// Only for what waits, while the others are being planned.
    mutating func countEveryoneWaiting() -> [AICall] { waiting == nil ? [] : Self.countEveryone(&waiting!.asks) }

    private static func countEveryone(_ asks: inout [Ask]) -> [AICall] {
        change(&asks) { ask in
            ask.request.leftOut.isEmpty ? ask.slots : ask.slots.map { MealSlot($0.place, replaces: $0.replaces, own: $0.own) }
        }
    }

    /// Takes over what waits in one that failed, without the meals that are planned now. Returns the calls that aren't
    /// needed any more.
    mutating func keep(_ failed: PlanJob) -> [AICall] {
        guard case .failed(let failure) = failed.status else { return [] }
        let places = places
        var asks = failed.asks
        let calls = Self.change(&asks) { $0.slots.filter { !places.contains($0.place) } }
        guard !asks.isEmpty else { return calls }
        waiting = Waiting(asks: asks, failure: failure)
        (mayHaveSaved, hasPlanned) = (failed.mayHaveSaved, failed.hasPlanned)
        return calls
    }

    /// One that stays as it was keeps its call, so its answer isn't lost and nothing is paid for twice.
    private static func change(_ asks: inout [Ask], _ slots: (Ask) -> [MealSlot]) -> [AICall] {
        var calls: [AICall] = []
        asks = asks.compactMap { ask in
            let slots = slots(ask)
            if slots == ask.slots { return ask }
            if ask.isOpen { calls.append(ask.call) }
            return slots.isEmpty ? nil : ask.with(slots)
        }
        return calls
    }

    /// Without the meals that hold other dishes by now than when they were asked for: those of one that failed, and those
    /// that wait. Returns the calls that aren't needed any more.
    mutating func settle(_ dishes: (MealPlace) -> [PlannedMeal.ID]) -> [AICall] {
        func settle(_ asks: inout [Ask]) -> [AICall] {
            for index in asks.indices {
                asks[index].settled.formUnion(asks[index].slots.filter { slot in
                    // One of them removed meanwhile is no reason: the rest is still to be replaced.
                    !dishes(slot.place).allSatisfy(slot.replaces.contains)
                }.map(\.place))
            }
            let over = asks.filter(\.slots.isEmpty)
            asks.removeAll(where: \.slots.isEmpty)
            return over.filter(\.isOpen).map(\.call)
        }
        var calls = isRunning ? [] : settle(&asks)
        if var left = waiting {
            calls += settle(&left.asks)
            waiting = left.asks.isEmpty ? nil : left
        }
        return calls
    }

    /// What waited, once this one is over. Nil when nothing did.
    var next: PlanJob? {
        guard let waiting else { return nil }
        var next = self
        (next.asks, next.status, next.waiting) = (waiting.asks, .failed(waiting.failure), nil)
        return next
    }

    /// What waited comes after the rest of this one.
    mutating func fail(_ failure: AIFailure) {
        status = .failed(failure)
        asks += waiting?.asks ?? []
        waiting = nil
    }

    /// Whether there is something that can be asked for again.
    var canGoOn: Bool { asks.contains { !$0.isRefused } }
    /// Then only the others can be.
    var isRefused: Bool { asks.contains(where: \.isRefused) }

    var slots: [MealSlot] { asks.flatMap(\.slots) }

    var places: Set<MealPlace> { Set(slots.map(\.place)) }
    var isRunning: Bool { status == .running }
}

private extension PlanJob.Ask {
    var firstDay: Day { slots.map(\.place.day).min()! }
}

extension UnplannedMeals {
    mutating func countEveryone() { slots = slots.map { MealSlot($0.place, replaces: $0.replaces, own: $0.own) } }
}

/// How planning ended, for the message.
struct PlanOutcome: Equatable {
    var result = PlanResult()
    var failure: AIFailure?
    /// Meals the person changed themselves: what isn't planned besides has nothing to do with it.
    var isByHand = false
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
    /// From today on, in the order they are eaten. All dishes of a meal are next to each other, the shared one first.
    private(set) var meals: [PlannedMeal] = []
    private(set) var errorMessage: String?
    /// One at a time. Stays after a failure, to try again.
    private(set) var job: PlanJob?
    /// Not planned because of an allergy, until they are planned again or dismissed.
    private(set) var blocked: [BlockedMeal] = []
    /// Not planned for another reason, until they are.
    private(set) var unplanned: [UnplannedMeals] = []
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

    /// Who has something else when the AI plans. Only people of this household; nobody as long as that isn't known.
    var separate: EatsSeparately {
        get {
            guard let household = household(), kept.household == household.id else { return EatsSeparately() }
            var known = kept.separate
            known.keep(household.members)
            return known
        }
        set { kept = KeptSeparate(household: household()?.id, separate: newValue) }
    }

    private struct KeptSeparate: Codable, Equatable {
        var household: UUID?
        var separate = EatsSeparately()
    }

    private var kept: KeptSeparate {
        didSet { if kept != oldValue { store.set(try? JSONEncoder().encode(kept), forKey: Self.separateKey) } }
    }

    /// New recipes were saved, or the plan has some this phone doesn't know yet.
    @ObservationIgnored var reloadRecipes: () async -> Void = {}
    @ObservationIgnored var knowsRecipe: (RecipeVariant.ID) -> Bool = { _ in true }
    @ObservationIgnored var onFinished: (PlanOutcome) -> Void = { _ in }
    /// Who is in the household now, also those only the server knows yet: a meal's warnings must not miss them. Empty
    /// until that is known.
    @ObservationIgnored var members: () -> Set<UUID> = { [] }
    /// The household as this phone last read it, without those only the server knows.
    @ObservationIgnored var household: () -> (id: UUID, members: Set<UUID>)? = { nil }
    /// Those who have left it since the app was opened. An older answer may still name them.
    @ObservationIgnored var gone: () -> Set<UUID> = { [] }
    /// Reads the household again. Throws when that isn't possible.
    @ObservationIgnored var reloadMembers: () async throws -> Void = {}
    /// The same, and the recipes' checks when they don't fit everyone's allergies any more.
    @ObservationIgnored var reloadChecks: () async throws -> Void = {}

    @ObservationIgnored private let service: any PlanService
    @ObservationIgnored private let store: UserDefaults
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Counts sign-outs, so answers that arrive after one are dropped.
    @ObservationIgnored private var resetCount = 0
    /// Counts local changes, so a load that began before one doesn't undo it on screen.
    @ObservationIgnored private var changeCount = 0
    @ObservationIgnored private var order = LoadOrder()
    /// Counts the times someone left the household: whoever was left out before the last one counts again.
    @ObservationIgnored private var leaveCount = 0
    /// What Undo needs to know of a removed dish.
    private struct Removal {
        /// The `leaveCount` then.
        let leaves: Int
        /// All dishes of its meal then.
        let before: [PlannedMeal]
    }

    @ObservationIgnored private var removals: [PlannedMeal.ID: Removal] = [:]
    /// Parts that show but aren't saved yet.
    @ObservationIgnored private var openParts: [PlannedMeal.ID: OpenPart] = [:]
    /// What had come out of the pot before a dish was marked as cooked, for Undo.
    @ObservationIgnored private var weighedBefore: [PlannedMeal.ID: CookedDish] = [:]

    private static let setupKey = "plan.setup"
    private static let separateKey = "plan.separate"

    init(service: any PlanService, store: UserDefaults = .standard) {
        self.service = service
        self.store = store
        setup = store.data(forKey: Self.setupKey).flatMap { try? JSONDecoder().decode(PlanSetup.self, from: $0) } ?? PlanSetup()
        kept = store.data(forKey: Self.separateKey).flatMap { try? JSONDecoder().decode(KeptSeparate.self, from: $0) } ?? KeptSeparate()
    }

    func dishes(at place: MealPlace) -> [PlannedMeal] { meals.filter { $0.place == place } }
    /// Its shared dish.
    func meal(at place: MealPlace) -> PlannedMeal? { meals.first { $0.place == place } }
    /// Who eats what there. Nil when nothing is planned.
    func table(at place: MealPlace) -> MealTable? { table(dishes(at: place)) }
    private func table(_ dishes: [PlannedMeal]) -> MealTable? { MealTable(dishes, members: members(), gone: gone()) }
    /// The one of a dish, as it is now, or as it was if it isn't in the plan any more.
    private func table(of dish: PlannedMeal) -> MealTable {
        table(meals.contains { $0.id == dish.id } ? dishes(at: dish.place).map { $0.id == dish.id ? dish : $0 } : [dish])!
    }
    /// Nil where nothing can be planned: the day is over, or the meal is cooked.
    func open(_ place: MealPlace) -> MealPlace? { place.day < Day() || dishes(at: place).contains(where: \.isCooked) ? nil : place }
    var isPlanning: Bool { job?.isRunning == true }

    /// Without those who have left the household since: if they come back, they count.
    func leftOut(of meal: PlannedMeal) -> Set<UUID> { meal.leftOut.subtracting(gone()) }
    /// Of the shared dish everyone but them and those with an own one, so also who joined since; of a cooked one, those who
    /// were there. Nil for everyone.
    func eaters(of meal: PlannedMeal) -> Set<UUID>? { table(of: meal).eaters(of: meal.id) }
    /// Of the recipe as it is now, for those who eat the meal. Nothing for a meal whose recipe isn't here.
    func check(_ dish: PlannedDish, in household: HouseholdInfo?) -> AllergyCheck {
        guard let variant = dish.variant else { return AllergyCheck() }
        return AllergyCheck(variant.current.checks, eaters: eaters(of: dish.meal), in: household)
    }
    /// Its variant, opened as planned.
    func route(to recipe: Recipe.ID, _ variant: RecipeVariant, for meal: PlannedMeal) -> RecipeRoute {
        .planned(recipe, OpenMeal(planned: meal.cooked.servings ?? meal.planned, of: variant, id: meal.id, place: meal.place))
    }
    /// Also those who have another dish of the same meal.
    func notEating(_ dish: PlannedMeal) -> Set<UUID> {
        let table = table(of: dish)
        guard table.seats.count > 1, let eaters = table.eaters(of: dish.id) else { return leftOut(of: dish) }
        return members().subtracting(eaters)
    }

    /// The whole meal of a dish, for the AI: the same people eat separately again, whatever the setup says by now.
    func slot(replacing meal: PlannedMeal) -> MealSlot {
        let table = table(of: meal)
        var own = table.own
        // When everyone eats separately, some of them have the shared dish.
        let sharing = table.seats.first?.eaters ?? table.members
        if own.count < MealTable.maxOwn, let theirs = asked(at: table.place, leavingOut: table.leftOut).first(where: { $0.people == sharing }) {
            own.insert(theirs, at: 0)
        }
        return withWishes(MealSlot(table.place, replaces: table.dishes.map(\.id), leftOut: table.leftOut, own: own))
    }

    private func asked(at place: MealPlace, leavingOut away: Set<UUID>) -> [OwnWish] {
        separate.own(at: place.meal, for: members().subtracting(away))
    }

    /// What they would like is always what the setup says now, and only when it is for exactly these people: else a wish
    /// could reach someone it wasn't written for, and one that was taken back would come again.
    private func withWishes(_ slot: MealSlot) -> MealSlot {
        let asked = asked(at: slot.place, leavingOut: slot.leftOut), members = members()
        let own = slot.own.map { own in
            OwnWish(people: own.people, wish: asked.first { $0.people == own.people.intersection(members) }?.wish)
        }
        return MealSlot(slot.place, replaces: slot.replaces, leftOut: slot.leftOut, own: own)
    }

    /// An empty place, for the AI, as the setup says.
    func slot(_ place: MealPlace, leavingOut away: Set<UUID>) -> MealSlot {
        MealSlot(place, leftOut: away, own: separate.own(at: place.meal, for: members()))
    }

    /// The whole meals of these dishes.
    func slots(replacing meals: [PlannedMeal]) -> [MealSlot] {
        let slots = meals.map(slot(replacing:))
        return slots.map(\.place).uniqued().compactMap { place in slots.first { $0.place == place } }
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
            meals = Self.inOrder(latest)
            for (id, part) in openParts { showPart(part, id) }
            state = .loaded
            settleJob()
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

    /// Meals that were planned after all, or by someone else, don't wait any more.
    private func settleJob() {
        guard var job else { return }
        let calls = job.settle { place in dishes(at: place).map(\.id) }
        self.job = job.isRunning || !job.asks.isEmpty ? job : job.next
        giveUp(calls)
    }

    private static func inOrder(_ meals: [PlannedMeal]) -> [PlannedMeal] { meals.sorted { ($0.place, $0.dish) < ($1.place, $1.dish) } }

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
        // Else someone who comes back later would eat separately without anyone saying so.
        if kept.household != nil, kept.household == household()?.id { separate = separate }
        leaveCount += 1
        changeCount += 1
        for index in meals.indices { meals[index].leftOut = [] }
        for index in blocked.indices { blocked[index].away = [] }
        for index in unplanned.indices { unplanned[index].countEveryone() }
        // One that is running does this itself. The old requests may still be.
        if let calls = isPlanning ? job?.countEveryoneWaiting() : job?.countEveryone() { giveUp(calls) }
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
    /// are saved does too. What waits after a failure goes on waiting, without these meals.
    func plan(_ slots: [MealSlot], preferFavourites: Bool? = nil, foods: [String] = []) {
        guard !isPlanning, !slots.isEmpty else { return }
        let old = slots.flatMap(\.replaces)
        var new = PlanJob(
            slots: slots, for: members(), preferFavourites: preferFavourites ?? setup.preferFavourites, foods: foods,
            replaced: meals.filter { old.contains($0.id) }.compactMap(\.variantID))
        blocked.removeAll { new.places.contains($0.place) }
        forget(new.places)
        if let job { giveUp(new.keep(job)) }
        start(new)
    }

    private func start(_ new: PlanJob) {
        job = new
        job?.status = .running
        let leaves = leaveCount
        task = Task { [weak self] in await self?.run(since: leaves) }
    }

    /// The whole meals of these dishes.
    func planAgain(_ meals: [PlannedMeal]) { plan(slots(replacing: meals)) }

    /// The same people as when it was asked for, and the food that no other dish of the plan uses. Meals that others planned
    /// since stay.
    func planAgain(_ meals: UnplannedMeals, _ stock: PlanStock) {
        plan(meals.slots.map(withWishes), foods: stock.unused(meals.foods, besides: Set(meals.slots.map(\.place))))
    }

    func dismiss(_ meals: UnplannedMeals) { forget(Set(meals.slots.map(\.place))) }

    private func forget(_ places: Set<MealPlace>) {
        for index in unplanned.indices { unplanned[index].slots.removeAll { places.contains($0.place) } }
        unplanned.removeAll { $0.slots.isEmpty }
    }

    /// After a lost answer: exactly the same request, so that nothing is planned or paid for twice.
    func retry() {
        guard var failed = job, !failed.isRunning, failed.canGoOn else { return }
        // Those stay without a plan, and have to say so once the rest is there.
        for ask in failed.asks where ask.isRefused { leave(UnplannedMeals(reason: .refused, slots: ask.slots, foods: ask.foods)) }
        failed.asks.removeAll(where: \.isRefused)
        // Meals that others planned since stay: the server compares.
        start(failed)
    }

    /// Stops the planning, or puts the failure away. The days that are done stay, and what waited since before can be
    /// tried again.
    func stop() {
        // Its last answer is there, but the plan was still being read.
        let isReading = isPlanning && job?.asks.first?.isOpen == false && job?.mayHaveSaved == true
        task?.cancel()
        task = nil
        giveUp(job?.asks.filter(\.isOpen).map(\.call) ?? [])
        job = isPlanning ? job?.next : nil
        if isReading { Task { await refresh() } }
    }

    private func giveUp(_ calls: [AICall]) {
        guard !calls.isEmpty else { return }
        // Of an earlier request, when reading the plan after it didn't work.
        let mayHaveSaved = job?.mayHaveSaved == true
        let generation = resetCount
        Task { [weak self, service] in
            var isSaved = mayHaveSaved
            for call in calls where await service.giveUp(call) { isSaved = true }
            if isSaved, let self, generation == self.resetCount { await self.refresh() }
        }
    }

    /// Tries a meal that broke an allergy again, maybe without someone.
    func planAgain(_ meal: BlockedMeal, leavingOut person: UUID? = nil) {
        let away = meal.away.union(person.map { [$0] } ?? [])
        plan([withWishes(MealSlot(meal.place, replaces: dishes(at: meal.place).map(\.id), leftOut: away, own: meal.own))])
    }

    func dismissBlocked(_ place: MealPlace) { blocked.removeAll { $0.place == place } }

    /// One request after the other: the next one then knows what is planned already. The days show as they come.
    private func run(since started: Int) async {
        let generation = resetCount
        func isOver() -> Bool { generation != resetCount || Task.isCancelled }
        var leaves = started, outcome = PlanOutcome()
        while !isOver(), job?.asks.isEmpty == false {
            if leaves != leaveCount {
                leaves = leaveCount
                giveUp(job!.countEveryone())
            }
            job!.asks[0].isOpen = true
            let ask = job!.asks[0]
            do {
                let result = try await service.plan(ask.request, ask.call)
                guard !isOver() else { return }
                // Before anything is read: Stop must not lose why a meal isn't planned.
                job!.asks[0].isOpen = false
                outcome.result += result
                if !result.planned.isEmpty { (job!.mayHaveSaved, job!.hasPlanned) = (true, true) }
                foods.removeAll(where: ask.foods.contains)
                show(result, of: ask, hasLeft: leaves != leaveCount)
                if !result.blocked.isEmpty { await meet(result.blocked.flatMap(\.dishes).flatMap(\.eaters)) }
                await refresh()
                guard !isOver() else { return }
                job!.asks.removeFirst()
            } catch {
                guard !isOver(), !Self.isCancellation(error) else { return }
                let failure = AIFailure(error)
                // Else it isn't running any more, and nothing of it is saved.
                if failure != .interrupted { job!.asks[0].isOpen = false }
                if failure == .refused { job!.asks[0].isRefused = true }
                if failure.mayHaveSaved { job!.mayHaveSaved = true }
                if failure.mayHaveSaved || !outcome.result.planned.isEmpty { await refresh() }
                guard !isOver() else { return }
                job!.fail(failure)
                if leaves != leaveCount { giveUp(job!.countEveryone()) }
                settleJob()
                // Else all of it was saved, and only the answer got lost.
                if job?.isRunning == false { outcome.failure = failure }
                return onFinished(outcome)
            }
        }
        guard !isOver() else { return }
        job = job?.next
        onFinished(outcome)
    }

    /// The cards for what isn't planned. When someone has left the household since it was asked for, everyone counts again.
    private func show(_ result: PlanResult, of ask: PlanJob.Ask, hasLeft: Bool) {
        blocked += result.blocked.map { meal in
            var meal = meal
            meal.away = hasLeft ? [] : ask.request.leftOut
            meal.own = ask.request.slots.first { $0.place == meal.place }?.own ?? []
            return meal
        }
        for (reason, places) in [(UnplannedMeals.Reason.failed, result.failed), (.tooMany, result.tooMany)] where !places.isEmpty {
            var meals = UnplannedMeals(reason: reason, slots: ask.request.slots.filter { places.contains($0.place) }, foods: ask.foods)
            if hasLeft { meals.countEveryone() }
            leave(meals)
        }
    }

    /// One card for each reason.
    private func leave(_ meals: UnplannedMeals) {
        if let index = unplanned.firstIndex(where: { $0.reason == meals.reason }) {
            unplanned[index].slots = (unplanned[index].slots + meals.slots).sorted { $0.place < $1.place }
            unplanned[index].foods = (unplanned[index].foods + meals.foods).uniqued()
        } else {
            unplanned.append(meals)
        }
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
    /// who just joined gets a serving. It is nil when the meal isn't the one that was changed any more: it stays. Nothing is
    /// said when what was wanted `isThere` by then: it was saved before, and only the answer got lost.
    func set(
        at place: MealPlace, seen: String?, question: () -> String?, isThere: (MealTable) -> Bool = { _ in false }, choice: () -> MealChoice?
    ) async -> Saved {
        let generation = resetCount
        do { try await reloadChecks() } catch { return .failed }
        guard generation == resetCount else { return .all }
        if let question = question(), question != seen { return .asks }
        if let choice = choice() { return await set([choice]) }
        await load()
        if let table = table(at: place), isThere(table) {
            haveBeenPlanned([place])
            return .all
        }
        let isCooked = dishes(at: place).contains(where: \.isCooked)
        onFinished(PlanOutcome(result: isCooked ? PlanResult(cooked: [place]) : PlanResult(kept: [place]), isByHand: true))
        return .notAll
    }

    /// Changes who eats what at a meal. `dishes` are those the person saw: when others are there by now, theirs stay.
    func change(
        _ place: MealPlace, dishes: [PlannedMeal.ID], seen: String?, question: () -> String?, isThere: (MealTable) -> Bool, _ change: (MealTable) -> MealChoice?
    ) async -> Saved {
        await set(at: place, seen: seen, question: question, isThere: isThere) {
            table(at: place).flatMap { Set($0.dishes.map(\.id)) == Set(dishes) ? change($0) : nil }
        }
    }

    /// Puts saved recipes in the plan. `notAll` when someone else changed one of the meals meanwhile; theirs stays.
    func set(_ choices: [MealChoice]) async -> Saved {
        let generation = resetCount
        do {
            let done = try await service.set(choices)
            guard generation == resetCount else { return .all }
            changeCount += 1
            haveBeenPlanned(Set(done.dishes.keys))
            let before = meals
            await load()
            return tellWhatStays(of: choices, done, before) ? .notAll : .all
        } catch {
            return .failed
        }
    }

    private func haveBeenPlanned(_ places: Set<MealPlace>) {
        blocked.removeAll { places.contains($0.place) }
        forget(places)
    }

    /// Whether the plan has this already, as after an answer that got lost. A dish that was to stay may have a new id, so
    /// `before` says what it was.
    private func isThere(_ choice: MealChoice, _ before: [PlannedMeal]) -> Bool {
        guard let table = table(at: choice.slot.place), table.leftOut == choice.slot.leftOut.subtracting(gone()) else { return false }
        func isSame(_ wanted: DishChoice, _ seat: MealTable.Seat) -> Bool {
            let isFood = switch wanted.food {
            case .recipe(let variant): seat.dish.variantID == variant
            case .stays(let id):
                seat.dish.id == id || seat.dish.variantID != nil && seat.dish.variantID == before.first { $0.id == id }?.variantID
            }
            // Nil says that a recipe is worked out, and that one that stays keeps what it has.
            var stays = false
            if case .stays = wanted.food { stays = true }
            return isFood && (wanted.servings == seat.dish.servings || stays && wanted.servings == nil)
                && (wanted.people == nil || wanted.people == seat.eaters) && (choice.ready == nil || choice.ready == seat.dish.timing.ready)
        }
        var own = table.seats.filter { !$0.dish.isShared }
        guard own.count == choice.own.count, let shared = table.seats.first(where: \.dish.isShared), isSame(choice.shared, shared) else { return false }
        for wanted in choice.own {
            guard let index = own.firstIndex(where: { isSame(wanted, $0) }) else { return false }
            own.remove(at: index)
        }
        return true
    }

    /// False when all were saved, or are there already. `before` is the plan the choices were made from.
    private func tellWhatStays(of choices: [MealChoice], _ done: SavedChoices, _ before: [PlannedMeal]) -> Bool {
        let open = choices.filter { done.dishes[$0.slot.place] == nil }
        let there = open.filter { !done.cooked.contains($0.slot.place) && isThere($0, before) }.map(\.slot.place)
        haveBeenPlanned(Set(there))
        let left = open.map(\.slot.place).filter { !there.contains($0) }
        guard !left.isEmpty else { return false }
        onFinished(PlanOutcome(result: PlanResult(
            kept: left.filter { !done.cooked.contains($0) }, cooked: left.filter { done.cooked.contains($0) }), isByHand: true))
        return true
    }

    /// Takes dishes out at once; a meal goes with all of them. Whoever loses only their own one is back on the shared one,
    /// and an own dish takes the place of a shared one. False when it couldn't be saved; they are back then.
    func remove(_ gone: [PlannedMeal]) async -> Bool {
        let generation = resetCount
        let ids = Set(gone.map(\.id)), places = Set(gone.map(\.place))
        for dish in gone {
            let there = dishes(at: dish.place)
            // The first time counts: they may be from before someone left, and are removed again after a failure.
            removals[dish.id] = Removal(
                leaves: removals[dish.id]?.leaves ?? leaveCount,
                before: there.contains { $0.id == dish.id } ? there : removals[dish.id]?.before ?? [dish])
        }
        changeCount += 1
        let before = meals.filter { places.contains($0.place) }
        meals = Self.inOrder(meals.filter { !places.contains($0.place) } + places.flatMap { place in
            withShared(before.filter { $0.place == place && !ids.contains($0.id) })
        })
        let rest = Set(before.map(\.id)).subtracting(ids)
        do {
            try await service.remove(Array(ids))
            guard generation == resetCount else { return true }
            // A load that began meanwhile may still have had them.
            changeCount += 1
            // The server knows better who eats what is left.
            if !rest.isEmpty { await load() }
            return true
        } catch {
            guard generation == resetCount else { return true }
            changeCount += 1
            for place in places where Set(dishes(at: place).map(\.id)) == Set(before.filter { $0.place == place }.map(\.id)).subtracting(ids) {
                meals.removeAll { $0.place == place }
                meals += before.filter { $0.place == place }.map { old in
                    var old = old
                    old.leftOut = leftOut(ofRemoved: old, with: gone.first { $0.place == place }!.id)
                    return old
                }
            }
            meals = Self.inOrder(meals)
            return false
        }
    }

    /// The same as the server does when a meal loses its shared dish: an own one takes its place, and the others at the
    /// table are left out by name.
    private func withShared(_ dishes: [PlannedMeal]) -> [PlannedMeal] {
        guard let first = dishes.first, !dishes.contains(where: \.isShared) else { return dishes }
        var dishes = dishes
        let index = dishes.firstIndex { !$0.isCooked } ?? dishes.firstIndex(of: first)!
        dishes[index].leftOut = members().subtracting(dishes.reduce(into: Set()) { $0.formUnion($1.forPeople ?? []) })
        dishes[index].dish = 0
        dishes[index].forPeople = nil
        return dishes
    }

    /// Nobody when someone has left the household since `removed` was.
    private func leftOut(ofRemoved meal: PlannedMeal, with removed: PlannedMeal.ID) -> Set<UUID> {
        removals[removed]?.leaves == leaveCount ? leftOut(of: meal) : []
    }

    /// Undoes `remove`: the meal is as before, with all its dishes, and the cooked ones are cooked again. A meal that someone
    /// else changed meanwhile stays. False when it has to be tried again, which only does what is still to do.
    func putBack(_ gone: [PlannedMeal]) async -> Bool {
        let generation = resetCount
        await load()
        guard generation == resetCount else { return true }
        var done = SavedChoices()
        let choices = gone.map(\.place).uniqued().compactMap { place -> MealChoice? in
            let there = dishes(at: place), wanted = before(gone.filter { $0.place == place })
            guard let first = wanted.first else { return nil }
            if there.count == wanted.count, wanted.allSatisfy({ dish in there.contains { isSame(dish, $0) } }) {
                done.dishes[place] = there.map { SavedChoices.Dish(id: $0.id, dish: $0.dish, variantID: $0.variantID) }
                return nil
            }
            return undo(first, wanted, Set(gone.map(\.id)))
        }
        do {
            if !choices.isEmpty {
                let saved = try await service.set(choices)
                done.dishes.merge(saved.dishes) { $1 }
                done.cooked = saved.cooked
            }
            for old in gone.map(\.place).uniqued().flatMap({ place in before(gone.filter { $0.place == place }) }) {
                let there = (done.dishes[old.place] ?? []).filter { $0.variantID == old.variantID }
                guard let dish = there.first(where: { ($0.dish == 0) == old.isShared }) ?? there.first, dish.id != old.id else { continue }
                // What came out of the pot belongs to a dish, and this is a new one.
                if old.isCooked {
                    _ = try await service.setCooked(true, old.cooked, dish.id)
                } else if !old.cooked.isEmpty {
                    _ = try await service.setAmount(old.cooked.amount, servings: old.cooked.servings, dish.id)
                }
            }
            guard generation == resetCount else { return true }
            changeCount += 1
            haveBeenPlanned(Set(done.dishes.keys))
            let before = meals
            await load()
            _ = tellWhatStays(of: choices, done, before)
            return true
        } catch {
            guard generation == resetCount else { return true }
            changeCount += 1
            await load()
            return false
        }
    }

    /// The dishes of a meal from before these were removed, as they were. One without a recipe can't come back, and then
    /// whoever had it is on the shared dish.
    private func before(_ removed: [PlannedMeal]) -> [PlannedMeal] {
        guard removed.contains(where: { $0.variantID != nil }), let first = removed.first else { return [] }
        let all = (removals[first.id]?.before ?? removed).map { dish in
            // As the person saw it, with who was left out then.
            var dish = removed.first { $0.id == dish.id } ?? dish
            if dish.isShared { dish.leftOut = leftOut(ofRemoved: dish, with: first.id) }
            return dish
        }
        return withShared(all.filter { dish in dish.variantID != nil || !removed.contains { $0.id == dish.id } })
    }

    private func isSame(_ old: PlannedMeal, _ now: PlannedMeal) -> Bool {
        old.variantID == now.variantID && old.isShared == now.isShared && (old.isShared || people(of: old) == people(of: now))
    }

    private func people(of own: PlannedMeal) -> Set<UUID> { ((own.isCooked ? own.eaters : nil) ?? own.forPeople ?? []).subtracting(gone()) }

    private func undo(_ shared: PlannedMeal, _ wanted: [PlannedMeal], _ removed: Set<PlannedMeal.ID>) -> MealChoice {
        func choice(_ dish: PlannedMeal) -> DishChoice {
            // What wasn't removed has its row still.
            guard removed.contains(dish.id), let variant = dish.variantID else {
                return DishChoice(food: .stays(dish.id), people: dish.isShared || dish.isCooked ? nil : people(of: dish))
            }
            return DishChoice(
                food: .recipe(variant), servings: dish.servings, people: dish.isShared ? nil : people(of: dish), cook: .some(dish.timing.cook))
        }
        let left = wanted.map(\.id).filter { !removed.contains($0) }
        let own = wanted.dropFirst().filter { !people(of: $0).isEmpty }
        return MealChoice(
            slot: MealSlot(shared.place, replaces: left, leftOut: shared.leftOut.subtracting(own.reduce(into: Set()) { $0.formUnion(people(of: $1)) })),
            shared: choice(shared), own: own.map(choice),
            // The time of what is left may be a newer one.
            ready: left.isEmpty ? shared.timing.ready : nil)
    }

    /// Nil for anyone, also when who was to cook has left.
    func cook(of meal: PlannedMeal) -> UUID? { meal.timing.cook.flatMap { gone().contains($0) ? nil : $0 } }

    /// When it should be ready, or who cooks. Shows at once. False when it couldn't be saved; it is as before then.
    func setTiming(_ change: TimingChange, _ id: PlannedMeal.ID) async -> Bool {
        guard !change.isEmpty else { return true }
        // Someone else picked another recipe meanwhile, or removed it.
        guard let meal = meals.first(where: { $0.id == id }) else { return false }
        let generation = resetCount, before = meal.timing
        // One time for the meal, and a cook for each dish.
        let edit = { (change: TimingChange) in
            self.changeCount += 1
            for index in self.meals.indices where self.meals[index].place == meal.place {
                self.meals[index].timing.apply(TimingChange(ready: change.ready, cook: self.meals[index].id == id ? change.cook : nil))
            }
        }
        edit(change)
        do {
            try await service.setTiming(change, id)
            // Again: a refresh may have read the old one meanwhile.
            if generation == resetCount { edit(change) }
            return true
        } catch {
            guard generation == resetCount else { return true }
            edit(TimingChange(ready: change.ready == nil ? nil : before.ready))
            if change.cook != nil, let index = meals.firstIndex(where: { $0.id == id }) { meals[index].timing.cook = before.cook }
            return false
        }
    }

    /// The planned dish that cooking this now is about: the one it was opened from, else the next one with this recipe.
    func nextToCook(_ variant: RecipeVariant.ID, opened: PlannedMeal.ID? = nil) -> PlannedMeal? {
        let next = meals.filter { $0.variantID == variant && !$0.isCooked }
        return next.first { $0.id == opened } ?? next.first
    }

    /// The food of a cooked meal isn't needed again. `servings` is how many were really cooked. One that isn't cooked after
    /// all has what was known of it before. When this throws, the meal shows as it was.
    func setCooked(_ isCooked: Bool, servings: Int? = nil, _ id: PlannedMeal.ID) async throws {
        let generation = resetCount, before = meals.first { $0.id == id }?.isCooked
        if isCooked, before == false { weighedBefore[id] = meals.first { $0.id == id }?.cooked }
        // The amount stays by itself, and someone else may have typed another one meanwhile.
        let cooked = isCooked ? CookedDish(servings: servings) : weighedBefore[id] ?? CookedDish()
        let show = { (isCooked: Bool) in
            self.changeCount += 1
            guard let index = self.meals.firstIndex(where: { $0.id == id }), self.meals[index].isCooked != isCooked else { return }
            // From now on it is for those who eat it at this moment.
            if isCooked { self.meals[index].eaters = self.eaters(of: self.meals[index]) }
            self.meals[index].isCooked = isCooked
        }
        // One that isn't cooked after all may have nobody left who eats it: then the meal has other dishes.
        let isAlone = meals.first { $0.id == id }.map { dishes(at: $0.place).count < 2 } ?? true
        show(isCooked)
        do {
            let answer = try await service.setCooked(isCooked, cooked, id)
            guard generation == resetCount else { return }
            if !isCooked { weighedBefore[id] = nil }
            // Again: a refresh may have read the old one meanwhile.
            show(isCooked)
            take(answer)
            if !isCooked, !isAlone { await load() }
        } catch {
            guard generation == resetCount else { return }
            if let before { show(before) }
            throw error
        }
    }

    /// The dish as the server has it now.
    private func take(_ answer: PlannedMeal) {
        changeCount += 1
        guard let index = meals.firstIndex(where: { $0.id == answer.id }) else { return }
        meals[index] = answer
        if let part = openParts[answer.id] { showPart(part, answer.id) }
    }

    // MARK: Who takes how much

    /// What this person takes of a dish. Shows at once; quick taps are saved one after the other, the latest last. A nil
    /// `size` goes back to what is worked out for them, and `shown` is what that is. False when it couldn't be saved; it is
    /// as before then.
    func setPart(_ size: Double?, shown: Double, _ id: PlannedMeal.ID, of person: UUID) async -> Bool {
        guard let before = meals.first(where: { $0.id == id }) else { return false }
        let generation = resetCount, isSaving = openParts[id] != nil
        openParts[id] = OpenPart(size: size, shown: shown, person: person)
        changeCount += 1
        showPart(openParts[id]!, id)
        // The save that is running picks this one up.
        guard !isSaving else { return true }
        var stored = before
        while let next = openParts[id] {
            do {
                let answer = try await service.setPart(next.size, id)
                guard generation == resetCount else { return true }
                stored = answer
                if openParts[id] == next { openParts[id] = nil }
                take(answer)
            } catch {
                guard generation == resetCount else { return true }
                openParts[id] = nil
                changeCount += 1
                if let index = meals.firstIndex(where: { $0.id == id }) {
                    (meals[index].parts, meals[index].toCook) = (stored.parts, stored.toCook)
                }
                // Someone removed it meanwhile, or gave them something else.
                if error.isRefusal { await load() }
                return false
            }
        }
        return true
    }

    private struct OpenPart: Equatable {
        let size: Double?
        let shown: Double
        let person: UUID
    }

    private func showPart(_ part: OpenPart, _ id: PlannedMeal.ID) {
        guard let index = meals.firstIndex(where: { $0.id == id }), let own = meals[index].parts.firstIndex(where: { $0.person == part.person })
        else { return }
        meals[index].parts[own].size = part.shown
        // As the server does, until it answers. What was cooked doesn't move.
        if !meals[index].isCooked, meals[index].servings == nil { meals[index].toCook = Portions.servings(meals[index].parts.map(\.size)) }
    }

    /// How much came out of the pot, and of how many servings when that is another number now. False when it couldn't be
    /// saved.
    func setAmount(_ amount: CookedDish.Amount?, servings: Int?, _ id: PlannedMeal.ID) async -> Bool {
        let generation = resetCount
        do {
            let answer = try await service.setAmount(amount, servings: servings, id)
            if generation == resetCount { take(answer) }
            return true
        } catch {
            guard generation == resetCount else { return true }
            if error.isRefusal { await load() }
            return false
        }
    }

    /// Back to the start when the person signs out.
    func reset() {
        resetCount += 1
        (openParts, weighedBefore) = ([:], [:])
        job = nil
        stop()
        state = .loading
        meals = []
        errorMessage = nil
        blocked = []
        unplanned = []
        foods = []
        path = []
        opensMeal = nil
        removals = [:]
        isChangingDays = false
        opensSetup = false
        // Names people of the household, and what they would like.
        kept = KeptSeparate()
    }

    /// For tests: waits until nothing is being planned.
    func wait() async { await task?.value }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
}
