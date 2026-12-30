#if DEBUG
import Foundation

/// The meals of a plan, changed as the server does it, as far as the app can tell. For sample mode and the tests.
struct SampleMeals {
    var meals: [PlannedMeal] = []
    var members: Set<UUID> = []
    /// What the server knows besides: the portions in the order people joined, the calories of a serving, and the goal of one
    /// of them. Without portions nothing is worked out.
    var portions: [(person: UUID, size: Double?)] = []
    var calories: [RecipeVariant.ID: Double] = [:]
    var goal: (person: UUID, goal: CalorieGoal)?
    /// Set by hand on a dish.
    var own: [PlannedMeal.ID: [UUID: Double]] = [:]

    /// Who takes how much, and what to cook. A dish that is cooked keeps what it had.
    mutating func workOut() {
        guard !portions.isEmpty else { return }
        for index in meals.indices where !meals[index].isCooked || meals[index].parts.isEmpty {
            let meal = meals[index]
            let elsewhere = at(meal.place).filter { $0.id != meal.id }.reduce(into: Set<UUID>()) { $0.formUnion($1.forPeople ?? []) }
            let eating = portions.filter { meal.forPeople?.contains($0.person) ?? !(meal.leftOut.contains($0.person) || elsewhere.contains($0.person)) }
            meals[index].parts = eating.map { eater in
                let byGoal = goal.flatMap { goal in
                    goal.person == eater.person
                        ? meal.variantID.flatMap { calories[$0] }.flatMap { goal.goal.part(of: meal.place.meal, perServing: $0)?.size } : nil
                }
                return EaterPart(person: eater.person, size: own[meal.id]?[eater.person] ?? byGoal ?? eater.size ?? 1)
            }
            meals[index].toCook = meal.servings ?? (eating.isEmpty ? 1 : Portions.servings(meals[index].parts.map(\.size)))
        }
    }

    mutating func setPart(_ size: Double?, of person: UUID, _ id: PlannedMeal.ID) -> PlannedMeal? {
        guard let index = meals.firstIndex(where: { $0.id == id }) else { return nil }
        own[id, default: [:]][person] = size
        if meals[index].isCooked, let part = meals[index].parts.firstIndex(where: { $0.person == person }) {
            meals[index].parts[part].size = size ?? portions.first { $0.person == person }?.size ?? 1
        }
        workOut()
        return meals[index]
    }

    mutating func setAmount(_ amount: CookedDish.Amount?, servings: Int?, _ id: PlannedMeal.ID) -> PlannedMeal? {
        guard let index = meals.firstIndex(where: { $0.id == id }) else { return nil }
        meals[index].cooked.amount = amount
        if let servings { meals[index].cooked.servings = servings }
        return meals[index]
    }

    func at(_ place: MealPlace) -> [PlannedMeal] { meals.filter { $0.place == place }.sorted { $0.dish < $1.dish } }

    /// Nil when it was saved, else why not.
    mutating func put(_ choice: MealChoice) -> String? {
        let place = choice.slot.place, there = at(place)
        guard Set(there.map(\.id)) == Set(choice.slot.replaces) else { return "changed" }
        func made(_ dish: DishChoice, _ number: Int) -> PlannedMeal? {
            var new: PlannedMeal
            switch dish.food {
            case .stays(let id):
                guard let old = there.first(where: { $0.id == id }) else { return nil }
                let people = old.isCooked ? old.forPeople : dish.people
                // Other people or servings make another dish of it.
                let isSame = old.servings == dish.servings ?? old.servings && (old.isShared || people == old.forPeople)
                new = PlannedMeal(
                    id: isSame ? id : UUID(), place: place, variantID: old.variantID, servings: dish.servings ?? old.servings,
                    eaters: old.eaters, isCooked: old.isCooked, timing: old.timing)
                if isSame { (new.toCook, new.parts, new.cooked) = (old.toCook, old.parts, old.cooked) }
                new.forPeople = number == 0 ? nil : people
            case .recipe(let variant):
                let timing = there.first { ($0.dish == 0) == (number == 0) }?.timing ?? there.first?.timing ?? MealTiming()
                new = PlannedMeal(id: UUID(), place: place, variantID: variant, servings: dish.servings, timing: timing)
                new.forPeople = number == 0 ? nil : dish.people
            }
            new.dish = number
            if number == 0 { new.leftOut = choice.slot.leftOut }
            if case .some(let cook) = dish.cook { new.timing.cook = cook }
            if let ready = choice.ready { new.timing.ready = ready }
            return new
        }
        let new = ([choice.shared] + choice.own).enumerated().map { made($1, $0) }
        // A cooked dish can't go.
        guard new.allSatisfy({ $0 != nil }) else { return "changed" }
        guard there.filter(\.isCooked).allSatisfy({ old in new.contains { $0?.id == old.id } }) else { return "cooked" }
        meals.removeAll { $0.place == place }
        meals += withShared(new.compactMap(\.self))
        return nil
    }

    mutating func remove(_ ids: [PlannedMeal.ID]) {
        for place in Set(meals.filter { ids.contains($0.id) }.map(\.place)) {
            let left = at(place).filter { !ids.contains($0.id) }
            meals.removeAll { $0.place == place }
            meals += withShared(left)
        }
    }

    /// An own dish takes the place of a shared one that is gone, or that nobody eats.
    private func withShared(_ dishes: [PlannedMeal]) -> [PlannedMeal] {
        var dishes = dishes
        let separate = dishes.reduce(into: Set<UUID>()) { $0.formUnion($1.forPeople ?? []) }
        if let shared = dishes.firstIndex(where: \.isShared) {
            guard dishes.count > 1, !dishes[shared].isCooked, !members.isEmpty,
                members.subtracting(dishes[shared].leftOut).subtracting(separate).isEmpty
            else { return dishes }
            dishes.remove(at: shared)
        }
        guard let first = dishes.indices.first else { return [] }
        (dishes[first].dish, dishes[first].forPeople, dishes[first].leftOut) = (0, nil, members.subtracting(separate))
        return dishes
    }

    mutating func setTiming(_ change: TimingChange, _ id: PlannedMeal.ID) {
        guard let place = meals.first(where: { $0.id == id })?.place else { return }
        for index in meals.indices where meals[index].place == place {
            meals[index].timing.apply(TimingChange(ready: change.ready, cook: meals[index].id == id ? change.cook : nil))
        }
    }

    @discardableResult
    mutating func setCooked(_ isCooked: Bool, _ cooked: CookedDish = CookedDish(), _ id: PlannedMeal.ID) -> PlannedMeal? {
        guard let index = meals.firstIndex(where: { $0.id == id }) else { return nil }
        meals[index].isCooked = isCooked
        if !isCooked { meals[index].cooked = CookedDish() }
        if let amount = cooked.amount { meals[index].cooked.amount = amount }
        if let servings = cooked.servings { meals[index].cooked.servings = servings }
        return meals[index]
    }

    func saved(_ places: Set<MealPlace>) -> SavedChoices {
        SavedChoices(dishes: Dictionary(uniqueKeysWithValues: places.map { place in
            (place, at(place).map { SavedChoices.Dish(id: $0.id, dish: $0.dish, variantID: $0.variantID) })
        }))
    }
}

/// A made-up plan for SwiftUI previews and sample mode (`SampleMode`). The launch argument `-samplePlan` picks
/// the outcome: `fail`, `nuts` (the last meal breaks Mihai's allergy), `someone` (changed the first meal), `half` (one is
/// missing a dish, and one is too many), `rest` (one is left out, and the second request fails, once) or `separate` (Ioana has her own dinner there already). Debug builds only.
actor PreviewPlanService: PlanService {
    private var saved = SampleMeals(members: Set(PreviewHouseholdService.sample.members.map(\.userID)))
    private let recipes: PreviewRecipeService
    private let household: PreviewHouseholdService?
    private let goal: PreviewCalorieGoalService?
    private let delay: Duration
    private let outcome = UserDefaults.standard.string(forKey: "samplePlan")
    private var isNew = true
    private var requests = 0

    init(
        recipes: PreviewRecipeService, household: PreviewHouseholdService? = nil, goal: PreviewCalorieGoalService? = nil, delay: Duration = .seconds(3)
    ) {
        (self.recipes, self.household, self.goal) = (recipes, household, goal)
        self.delay = delay
    }

    private func workOut() async throws {
        let home = try await household?.current() ?? PreviewHouseholdService.sample
        saved.portions = home.members.map { ($0.userID, $0.portion) }
        saved.goal = try await goal?.goal().map { (PreviewHouseholdService.me, $0) }
        saved.calories = try await recipes.recipes().flatMap(\.variants).reduce(into: [:]) { $0[$1.id] = $1.current.nutrition?.perServing?.kcal }
        saved.workOut()
    }

    func meals(from day: Day) async throws -> [PlannedMeal] {
        if isNew, outcome == "separate" {
            isNew = false
            let tomorrow = Day().adding(days: 1), me = MealTiming(cook: PreviewHouseholdService.me)
            let nuts = await recipes.withNuts()
            let shared = [await recipes.nextForPlan(), await recipes.nextForPlan()]
            for (index, variant) in shared.enumerated() {
                let place = MealPlace(day: tomorrow, meal: index == 0 ? .dinner : .lunch)
                saved.meals.append(PlannedMeal(id: UUID(), place: place, variantID: variant, servings: nil, timing: me))
                guard index == 0 else { continue }
                saved.meals.append(PlannedMeal(
                    id: UUID(), place: place, dish: 1, forPeople: [PreviewRecipeService.ioana], variantID: nuts, servings: nil, timing: me))
            }
        }
        try await workOut()
        return saved.meals.filter { $0.place.day >= day }
    }

    func plan(_ request: PlanRequest, _ call: AICall) async throws -> PlanResult {
        try await Task.sleep(for: delay)
        if outcome == "fail" { throw AIFailure.interrupted }
        requests += 1
        if outcome == "rest", requests == 2 { throw AIFailure.unavailable }
        var result = PlanResult()
        let people = PreviewHouseholdService.sample.members.map(\.userID).filter { !request.leftOut.contains($0) }
        for (index, slot) in request.slots.enumerated() {
            if outcome == "someone", index == 0 {
                result.kept.append(slot.place)
                continue
            }
            if outcome == "rest", requests == 1, index == 1 {
                result.failed.append(slot.place)
                continue
            }
            if outcome == "half", index >= request.slots.count - 2 {
                if index == request.slots.count - 1 { result.tooMany.append(slot.place) } else { result.failed.append(slot.place) }
                continue
            }
            if outcome == "nuts", !request.leftOut.contains(PreviewRecipeService.mihai), index == request.slots.count - 1 {
                let cake = BlockedMeal.Dish(
                    title: call.language == "ro" ? "Prăjitură cu nuci" : "Walnut cake",
                    checks: [MemberCheck(userID: PreviewRecipeService.mihai, conflicts: [
                        AllergyConflict(allergy: "nuts", allergen: "nuts", ingredient: 0, step: nil, text: call.language == "ro" ? "nuci" : "walnuts"),
                    ])],
                    eaters: slot.own.first { $0.people.contains(PreviewRecipeService.mihai) }.map { Array($0.people) } ?? people)
                result.blocked.append(BlockedMeal(place: slot.place, dishes: [cake]))
                continue
            }
            var own: [DishChoice] = []
            let shared = DishChoice(food: .recipe(await recipes.nextForPlan()), cook: PreviewHouseholdService.me)
            for wish in slot.own {
                own.append(DishChoice(
                    food: .recipe(await recipes.nextForPlan()), people: wish.people, cook: PreviewHouseholdService.me))
            }
            _ = saved.put(MealChoice(
                slot: MealSlot(slot.place, replaces: saved.at(slot.place).map(\.id), leftOut: slot.leftOut), shared: shared, own: own))
            result.planned.append(slot.place)
        }
        return result
    }

    func stop(_ call: AICall) async throws -> Bool { true }

    func set(_ choices: [MealChoice]) async throws -> SavedChoices {
        try await Task.sleep(for: .milliseconds(300))
        let done = choices.filter { saved.put($0) == nil }
        return saved.saved(Set(done.map(\.slot.place)))
    }

    func remove(_ ids: [PlannedMeal.ID]) async throws { saved.remove(ids) }
    func setTiming(_ change: TimingChange, _ id: PlannedMeal.ID) async throws { saved.setTiming(change, id) }

    func setCooked(_ isCooked: Bool, _ cooked: CookedDish, _ id: PlannedMeal.ID) async throws -> PlannedMeal {
        try found(saved.setCooked(isCooked, cooked, id))
    }

    func setAmount(_ amount: CookedDish.Amount?, servings: Int?, _ id: PlannedMeal.ID) async throws -> PlannedMeal {
        try await Task.sleep(for: .milliseconds(300))
        return try found(saved.setAmount(amount, servings: servings, id))
    }

    func setPart(_ size: Double?, _ id: PlannedMeal.ID) async throws -> PlannedMeal {
        try await Task.sleep(for: .milliseconds(300))
        return try found(saved.setPart(size, of: PreviewHouseholdService.me, id))
    }

    private func found(_ meal: PlannedMeal?) throws -> PlannedMeal {
        guard let meal else { throw APIError.refused(.gone) }
        return meal
    }
}
#endif
