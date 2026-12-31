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
    var mealToCook: PlannedMeal.ID?
    /// Whose phone it is. Until then nobody knows what is being cooked, so no notification goes.
    private(set) var owner: Owner?

    struct Owner: Equatable {
        let user: UUID
        let household: UUID
    }

    private static let file = "cooking.json"
    /// The main button does something else right after a tap, so the second one of a double tap mustn't count.
    static let settling: TimeInterval = 0.6

    @ObservationIgnored private let store: PhoneStore
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var lastTap: Date?
    /// For "Cooked it" at the end. It lives as long as this cooking.
    @ObservationIgnored private var cooked: (id: Cooking.ID, model: CookedModel)?

    init(store: PhoneStore, clock: @escaping () -> Date = Date.init) {
        self.store = store
        self.clock = clock
    }

    var now: Date { clock() }
    var isCooking: Bool { cooking != nil }

    /// Reads what this person was cooking in this household. What someone else was, goes.
    func resume(for owner: Owner) {
        guard self.owner != owner else { return }
        (cooking, wanted, looking, cooked) = (nil, nil, nil, nil)
        self.owner = owner
        guard let kept = store.read(Cooking.self, from: Self.file) else { return }
        if kept.user == owner.user, kept.household == owner.household { cooking = kept } else { store.erase(Self.file) }
    }

    /// When the person signs out or leaves the household.
    func reset() {
        (cooking, wanted, looking, owner, mealToCook, cooked, lastTap) = (nil, nil, nil, nil, nil, nil, nil)
        store.erase(Self.file)
    }

    // MARK: Which recipe

    /// With another one on the stove it waits for an answer.
    func begin(_ new: Cooking) {
        guard let cooking else { return start(new) }
        // The same again, as with a second tap on a reminder: it goes on.
        if cooking.variant == new.variant, cooking.meal?.id == new.meal?.id, !cooking.isFinished { return }
        wanted = new
    }

    /// "Stop it": the other one begins, from now.
    func stopForWanted() {
        guard let wanted else { return }
        self.wanted = nil
        start(wanted)
    }

    func keepCooking() { wanted = nil }

    /// Also after "Cooked it".
    func stop() {
        (cooking, wanted, looking, cooked) = (nil, nil, nil, nil)
        store.erase(Self.file)
    }

    private func start(_ new: Cooking) {
        (looking, cooked, lastTap) = (nil, nil, now)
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

    // MARK: Steps and timers

    /// The one on the screen.
    var shown: Int { looking ?? cooking?.step ?? 0 }

    /// One that is done is only looked at.
    func show(_ step: Int) {
        guard let cooking, !cooking.isFinished else { return }
        if cooking.done.contains(step) { return looking = step }
        guard cooking.isOpen(step) else { return }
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
        lastTap = now
        edit { $0.stopTimer(step) }
    }

    /// Once for each cooking: that this phone won't ring with the app closed.
    func saidItIsSilent() { edit { $0.saidItIsSilent = true } }

    // MARK: The recipe meanwhile

    /// The checks and step times of the very version that is being cooked can get newer. A newer version, or a recipe that is
    /// gone, changes nothing.
    func recipesChanged(_ recipes: RecipesModel, in household: HouseholdInfo?) {
        guard let cooking, let now = recipes.current(of: cooking) else { return }
        let isFresh = !recipes.mayBeOutdated && household != nil
        edit {
            if let times = now.times { $0.add(times) }
            if isFresh {
                $0.safety.checks = now.checks
                $0.safety.allergies = household?.allergies ?? [:]
            }
        }
    }

    // MARK: The end

    /// The same one until this cooking is over, also after the app was closed.
    func cookedModel() -> CookedModel? {
        guard let cooking else { return nil }
        if let cooked, cooked.id == cooking.id { return cooked.model }
        let model = CookedModel(cooking.content, servings: cooking.servings, opened: cooking.meal?.id, kept: cooking.sent)
        model.onKeep = { [weak self, id = cooking.id] kept in
            guard self?.cooking?.id == id else { return }
            self?.edit { $0.sent = kept }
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

extension HouseholdInfo {
    var allergies: [UUID: [String]] { Dictionary(people.map { ($0.id, $0.allergies) }) { $1 } }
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
        let planned = open.flatMap { plan.dish(of: $0, showing: variant.id) }, dish = planned?.isCooked == false ? planned : nil
        let ready = readyBy ?? dish.flatMap { plan.start(of: $0, variant.current, in: home)?.ready }
        let away = open.map { plan.leavesOut($0, showing: variant.id) } ?? recipes.leftOut(of: recipe.id)
        let safety = Safety(
            checks: variant.current.checks, allergies: recipes.mayBeOutdated ? [:] : home.allergies, away: away,
            awayInPlan: open.map { plan.leftOut(of: $0, showing: variant.id) } ?? [],
            apart: open?.place.map { plan.keepApart(at: $0, recipes, in: home) } ?? [])
        self.init(
            user: home.currentUserID, household: home.id, recipe: recipe.id, variant: variant.id, version: variant.current.id,
            title: recipe.title, content: variant.current.content, times: variant.current.times,
            servings: recipes.servings(of: variant, meal: open), meal: dish.map { Meal(id: $0.id, place: $0.place) },
            readyBy: ready.flatMap { now.timeIntervalSince($0) < Self.old ? $0 : nil }, safety: safety, now: now)
    }
}

// MARK: Allergies

extension PlanModel {
    /// The dish that is being cooked, as it is in the plan now: saved again, it has a new id.
    func dish(of cooking: Cooking) -> PlannedMeal? { dishes(of: cooking).first { $0.id == cooking.meal?.id } ?? dishes(of: cooking).first }

    private func dishes(of cooking: Cooking) -> [PlannedMeal] {
        guard let meal = cooking.meal else { return [] }
        return meals.filter { $0.variantID == cooking.variant && ($0.id == meal.id || $0.place == meal.place) }
    }

    /// Whom all of the meal with this recipe leaves out now. Nil while nobody knows, and nobody once it isn't in the plan.
    fileprivate func away(from cooking: Cooking) -> Set<UUID>? {
        guard state == .loaded, cooking.meal != nil else { return nil }
        let away = dishes(of: cooking).map(notEating)
        return away.dropFirst().reduce(away.first ?? []) { $0.intersection($1) }
    }
}

extension Cooking {
    /// The warnings of the version that is being cooked, whatever happens to the recipe. When in doubt it warns: about someone
    /// the plan counts again, and about an allergy nobody checked this version for.
    @MainActor
    func check(_ recipes: RecipesModel, _ plan: PlanModel, in household: HouseholdInfo?) -> AllergyCheck {
        var checks = recipes.current(of: self)?.checks ?? safety.checks
        if recipes.current(of: self) == nil || recipes.mayBeOutdated {
            for person in household?.people ?? [] {
                let new = person.allergies.filter { safety.allergies[person.id]?.contains($0) != true }
                // Someone without a check gets all of theirs as unchecked anyway.
                guard !new.isEmpty, let index = checks.firstIndex(where: { $0.userID == person.id }) else { continue }
                let known = checks[index].unchecked + checks[index].conflicts.map(\.allergy)
                checks[index].unchecked += new.filter { !known.contains($0) }
            }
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
