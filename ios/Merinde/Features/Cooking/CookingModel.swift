import Foundation
import Observation

/// Owns what is being cooked on this phone: one recipe at a time, for one person. Every change is written down at once, so a
/// closed app goes on where it was.
@MainActor
@Observable
final class CookingModel {
    private(set) var cooking: Cooking?
    /// Asked for while something else is being cooked. The person has to say which one it is.
    private(set) var wanted: Cooking?
    /// A step that is done and only looked at. Nothing changes by it.
    private(set) var looking: Int?
    /// "Start cooking" on a reminder, until the plan and the recipes are here.
    private(set) var asked: Asked?
    /// Whose phone it is. Until then nobody knows what is being cooked, so no notification goes.
    private(set) var owner: Owner?

    struct Owner: Equatable {
        let user: UUID
        let household: UUID
    }

    struct Asked: Equatable {
        let meal: PlannedMeal.ID
        let at: Date
    }

    private static let file = "cooking.json"
    /// Later than this after a tap, nobody expects cooking mode to open any more.
    static let patience: TimeInterval = 120
    /// The main button does something else right after a tap, so the second one of a double tap mustn't count.
    static let settling: TimeInterval = 0.6

    @ObservationIgnored private let store: PhoneStore
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var lastTap: Date?
    /// Ended timers that someone has seen and left for later. The bar still says so.
    private var later: Set<Cooking.Timer> = []
    /// For "Cooked it" at the end. It lives as long as this cooking.
    @ObservationIgnored private var cooked: (id: Cooking.ID, model: CookedModel)?

    init(store: PhoneStore, clock: @escaping () -> Date = Date.init) {
        self.store = store
        self.clock = clock
    }

    var now: Date { clock() }
    var isCooking: Bool { cooking != nil }
    /// Closed, while it goes on: a bar over the tabs leads back.
    var isAside: Bool { cooking?.asideSince != nil }
    /// Full screen.
    var isShown: Bool { isCooking && !isAside }

    /// Reads what this person was cooking in this household. What someone else was, goes.
    func resume(for owner: Owner) {
        guard self.owner != owner else { return }
        (cooking, wanted, looking, cooked, later) = (nil, nil, nil, nil, [])
        self.owner = owner
        guard let kept = store.read(Cooking.self, from: Self.file) else { return }
        if kept.user == owner.user, kept.household == owner.household { cooking = kept } else { store.erase(Self.file) }
    }

    /// iOS has started the app unseen, for a button outside it. What is on file belongs to whoever is signed in: signing out erases it.
    func wake() {
        guard owner == nil, let kept = store.read(Cooking.self, from: Self.file) else { return }
        (cooking, owner) = (kept, Owner(user: kept.user, household: kept.household))
    }

    /// When the person signs out or leaves the household.
    func reset() {
        (cooking, wanted, looking, owner, asked, cooked, lastTap, later) = (nil, nil, nil, nil, nil, nil, nil, [])
        store.erase(Self.file)
    }

    // MARK: Which recipe

    func ask(for meal: PlannedMeal.ID) { asked = Asked(meal: meal, at: now) }

    /// The meal to begin with, once. Nil when it took too long.
    func takeAsked() -> PlannedMeal.ID? {
        defer { asked = nil }
        return asked.flatMap { abs(now.timeIntervalSince($0.at)) < Self.patience ? $0.meal : nil }
    }

    /// What is on the stove goes on. With another one there, or this one from an earlier day, it waits for an answer.
    func begin(_ new: Cooking) {
        guard cooking != nil else { return start(new) }
        if goesOn(new.variant, for: new.target) { return comeBack() }
        wanted = new
    }

    /// Whether "Start cooking" there goes back to what is on the stove.
    func goesOn(_ variant: RecipeVariant.ID, for page: CookedTarget) -> Bool { isOnStove(variant, for: page) && leftSince == nil }

    /// Set when what is wanted is on the stove already, but was left on an earlier day. It may be another pot by now.
    var wantedAgain: Date? { wanted.flatMap { isOnStove($0.variant, for: $0.target) ? leftSince : nil } }

    /// It is the one from then.
    func goOn() {
        wanted = nil
        edit { $0.goOn(at: now) }
        comeBack()
    }

    /// "Cooked it" is on its way. Until it is known how that went, nothing stops this cooking.
    var isSaving: Bool { cooked?.model.isSaving == true }

    /// "Stop it": the other one begins, from now.
    func stopForWanted() {
        guard let wanted, !isSaving else { return }
        self.wanted = nil
        start(wanted)
    }

    func keepCooking() { wanted = nil }

    /// After "Cooked it". The one that was asked for meanwhile begins. False when it is over already.
    func end(_ id: Cooking.ID) -> Bool {
        guard cooking?.id == id else { return false }
        if wanted != nil { stopForWanted() } else { stop() }
        return true
    }

    func stop() {
        (cooking, wanted, looking, cooked, later) = (nil, nil, nil, nil, [])
        store.erase(Self.file)
    }

    private func start(_ new: Cooking) {
        (looking, cooked, lastTap, later) = (nil, nil, now, [])
        cooking = new
        save()
    }

    private func save() { if let cooking { store.write(cooking, to: Self.file) } }

    private func edit(_ change: (inout Cooking) -> Void) {
        guard var changed = cooking else { return }
        change(&changed)
        guard changed != cooking else { return }
        cooking = changed
        save()
    }

    // MARK: Put aside

    /// Closes the cooking screen. The place and the timers stay.
    func putAside() { edit { $0.asideSince = $0.asideSince ?? now } }

    func comeBack() {
        guard isAside else { return }
        lastTap = now
        edit { $0.asideSince = nil }
    }

    /// The timer that ended first and that nobody has answered, while cooking is put aside. On its own screen it shows there.
    func unanswered(at now: Date) -> Cooking.Timer? {
        guard isAside, let cooking, !cooking.isFinished else { return nil }
        return cooking.ended(at: now).first { !later.contains($0) }
    }

    func answerLater(_ timer: Cooking.Timer) { later.insert(timer) }

    /// When something last happened to it, if that was on an earlier day and no timer runs. Then only the cook knows whether it is
    /// still this pot. Opening and closing it again changes nothing about that.
    var leftSince: Date? {
        guard let cooking, cooking.running(at: now).isEmpty else { return nil }
        let since = cooking.lastTouched(at: now)
        return Day(since) < Day(now) ? since : nil
    }

    /// Whether a recipe's page is about what is on the stove. Then "Cooked it" there is saved as at the end of cooking, once. Only two
    /// meals tell two pots of the same recipe apart. The same dish saved again has a new id.
    func isOnStove(_ variant: RecipeVariant.ID, for page: CookedTarget) -> Bool {
        guard let cooking, cooking.variant == variant else { return false }
        guard case .dish(let mine) = cooking.target, case .dish(let theirs) = page else { return true }
        return mine.id == theirs.id || (mine.place == theirs.place && mine.people == theirs.people)
    }

    /// "Cooked it" didn't get through, and they have closed it since.
    var saveFailed: Bool { cooking?.isFinished == true && cooked?.model.didFail == true }

    /// Whether the phone mustn't lock: while cooking is on the screen, and put aside when only the open app can ring a timer.
    func needsScreen(at now: Date, ringsItself: Bool) -> Bool {
        guard let cooking, !cooking.isFinished else { return false }
        return isShown || (ringsItself && !cooking.running(at: now).isEmpty)
    }

    // MARK: Steps and timers

    /// The one on the screen.
    var shown: Int { looking ?? cooking?.step ?? 0 }

    /// One that is done is only looked at.
    func show(_ step: Int) {
        guard let cooking, !cooking.isFinished else { return }
        if cooking.done.contains(step) { return looking = step }
        guard cooking.canOpen(step) else { return }
        looking = nil
        lastTap = now
        edit { $0.open(step, at: now) }
    }

    /// The one before or after it that can be looked at.
    func neighbour(_ offset: Int) -> Int? {
        guard let visible = cooking?.visible, let place = visible.firstIndex(of: shown), visible.indices.contains(place + offset) else { return nil }
        return visible[place + offset]
    }

    func backToOpen() {
        looking = nil
        lastTap = now
    }

    /// From the main button, which was something else a moment ago when it is tapped twice.
    func tap(_ change: (inout Cooking, Date) -> Void) {
        let now = now
        if let lastTap, (0..<Self.settling).contains(now.timeIntervalSince(lastTap)) { return }
        lastTap = now
        edit { change(&$0, now) }
    }

    func startTimer(_ step: Int) { tap { $0.startTimer(step, at: $1) } }
    /// `warnings` are those that were on the screen in full: from now on they are short.
    func finish(_ step: Int, seen warnings: [String] = []) {
        tap {
            $0.finish(step, at: $1)
            $0.safety.seen.formUnion(warnings)
        }
    }

    /// Two taps are two minutes.
    func addMinute(_ step: Int) {
        let now = now
        edit { $0.addMinute(step, at: now) }
    }

    func stopTimer(_ step: Int) {
        let now = now
        lastTap = now
        edit { $0.stopTimer(step, at: now) }
    }

    /// Once for each cooking: that this phone won't ring with the app closed.
    func saidItIsSilent() { edit { $0.saidItIsSilent = true } }

    func liveBegan(_ id: Cooking.ID, at now: Date) {
        guard cooking?.id == id else { return }
        edit { $0.liveSince = now }
    }

    /// Live Activities are off in Settings, so iOS has taken it away and not the person. Allowed again, it may come back.
    func liveTurnedOff() { edit { $0.liveSince = nil } }

    // MARK: The recipe meanwhile

    /// The checks and step times of the very version that is being cooked can get newer. A newer version, or a recipe that is
    /// gone, changes nothing.
    func recipesChanged(_ recipes: RecipesModel) {
        guard let cooking, let now = recipes.current(of: cooking) else { return }
        edit {
            if let times = now.times { $0.add(times) }
            // Together: what the checks were made for, not what is known by now.
            if let checkedFor = recipes.checkedFor { ($0.safety.checks, $0.safety.allergies) = (now.checks, checkedFor) }
        }
    }

    // MARK: The end

    /// The same one until this cooking is over, also after the app was closed.
    func cookedModel() -> CookedModel? {
        guard let cooking else { return nil }
        if let cooked, cooked.id == cooking.id { return cooked.model }
        let model = CookedModel(cooking.content, servings: cooking.servings, for: cooking.target, kept: cooking.kept)
        model.onKeep = { [weak self, id = cooking.id] kept in
            guard self?.cooking?.id == id else { return }
            self?.edit { $0.kept = kept }
        }
        cooked = (cooking.id, model)
        return model
    }

    /// "Cooked it" is where "Done" was a moment ago.
    var isSettled: Bool { !(lastTap.map { (0..<Self.settling).contains(now.timeIntervalSince($0)) } ?? false) }
}

extension RecipesModel {
    /// The version that is being cooked, when it still is the current one of its variant.
    func current(of cooking: Cooking) -> RecipeVersion? {
        let version = recipe(ofVariant: cooking.variant)?.variants.first { $0.id == cooking.variant }?.current
        return version?.id == cooking.version ? version : nil
    }
}

// MARK: Beginning

extension Cooking {
    /// A ready-by time that passed longer ago than this was for another time the meal was to be cooked.
    private static let old: TimeInterval = 12 * 3600

    /// As the recipe is on the screen: for the servings and without the people picked there. `open` is the planned meal it is
    /// open for, and `readyBy` a time picked just now instead of the meal's.
    @MainActor
    init(
        _ recipe: Recipe, _ variant: RecipeVariant, for open: OpenMeal? = nil, readyBy: Date? = nil, _ recipes: RecipesModel, _ plan: PlanModel,
        in home: HouseholdInfo, now: Date
    ) {
        let target = open.map { plan.target(of: $0, showing: variant.id) } ?? .recipe(on: Day(now))
        let planned = open == nil ? nil : plan.dish(for: target, variant.id, now: now), dish = planned?.isCooked == false ? planned : nil
        var meal: Meal?, fromRecipes: Day?
        switch target {
        case .dish(let opened): meal = planned.map(Meal.init) ?? opened
        case .recipe(let day): fromRecipes = day
        case .nothing: break
        }
        let ready = readyBy ?? dish.flatMap { plan.start(of: $0, variant.current, in: home)?.ready }
        let away = open.map { plan.leavesOut($0, showing: variant.id) } ?? recipes.leftOut(of: recipe.id)
        let safety = Safety(
            checks: variant.current.checks, allergies: recipes.checkedFor ?? [:], away: away,
            awayInPlan: open.map { plan.leftOut(of: $0, showing: variant.id) } ?? [],
            apart: open?.place.map { plan.keepApart(at: $0, recipes, in: home) } ?? [])
        self.init(
            user: home.currentUserID, household: home.id, recipe: recipe.id, variant: variant.id, version: variant.current.id,
            title: recipe.title, content: variant.current.content, times: variant.current.times,
            servings: recipes.servings(of: variant, meal: open), meal: meal, fromRecipes: fromRecipes,
            readyBy: ready.flatMap { now.timeIntervalSince($0) < Self.old ? $0 : nil }, safety: safety, now: now)
        cover = recipe.cover
    }
}

// MARK: Allergies

extension PlanModel {
    /// All with the recipe, also someone else's: when in doubt, a person counts. By its id also when its recipe was deleted.
    private func dishes(of cooked: Cooking.Meal, showing variant: RecipeVariant.ID) -> [PlannedMeal] {
        meals.filter { $0.id == cooked.id || ($0.place == cooked.place && $0.variantID == variant) }
    }

    /// Whom all of the meal with this recipe leaves out now. Nil while nobody knows, and nobody once it isn't in the plan.
    fileprivate func away(from cooking: Cooking) -> Set<UUID>? {
        guard state == .loaded, let meal = cooking.meal else { return nil }
        let away = dishes(of: meal, showing: cooking.variant).map(notEating)
        return away.dropFirst().reduce(away.first ?? []) { $0.intersection($1) }
    }
}

extension Cooking {
    /// The warnings of the version that is being cooked, whatever happens to the recipe. When in doubt it warns: about someone
    /// the plan counts again, and about an allergy nobody checked this version for.
    @MainActor
    func check(_ recipes: RecipesModel, _ plan: PlanModel, in household: HouseholdInfo?) -> AllergyCheck {
        let current = recipes.current(of: self)
        var checks = current?.checks ?? safety.checks
        let checkedFor = current == nil ? safety.allergies : recipes.checkedFor ?? safety.allergies
        for person in household?.people ?? [] {
            let new = person.allergies.filter { checkedFor[person.id]?.contains($0) != true }
            // Someone without a check gets all of theirs as unchecked anyway.
            guard !new.isEmpty, let index = checks.firstIndex(where: { $0.userID == person.id }) else { continue }
            let known = checks[index].unchecked + checks[index].conflicts.map(\.allergy)
            checks[index].unchecked += new.filter { !known.contains($0) }
        }
        // Whom the plan left out, and doesn't any more, eats.
        let back = plan.away(from: self).map(safety.awayInPlan.subtracting) ?? []
        let known = recipes.knownPeople, everyone = known.isEmpty ? known : known.union(checks.map(\.userID))
        return AllergyCheck(checks, eaters: everyone.without(safety.away.subtracting(back)), in: household)
    }

    /// Of the dishes at the same table. The last known ones when nobody can say.
    @MainActor
    func keepApart(_ recipes: RecipesModel, _ plan: PlanModel, in household: HouseholdInfo?) -> [KeepApart] {
        guard let meal, plan.state == .loaded else { return safety.apart }
        let now = plan.keepApart(at: meal.place, recipes, in: household)
        return now.isEmpty ? safety.apart : now
    }
}
