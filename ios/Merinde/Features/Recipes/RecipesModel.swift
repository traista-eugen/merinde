import Foundation
import Observation

enum RecipesState: Equatable {
    case loading
    case loaded
    /// The first load failed; there is nothing to show.
    case failed(String)
}

/// One request to write a recipe, from tapping "Write recipe" until its result is dealt with.
struct RecipeJob: Equatable, Identifiable {
    enum Status: Equatable {
        case writing
        case done(GeneratedRecipe)
        case failed(AIFailure)
    }

    let id: UUID
    var request: RecipeRequest
    /// The same as long as the request is.
    var call = AICall()
    /// Everyone's when it was asked for, to tell whether the check of a recipe that isn't saved is still right.
    var allergies: [UUID: [String]]?
    var status: Status

    /// Everyone it was asked or checked for.
    var people: Set<UUID> {
        guard case .done(let result) = status else { return request.eaters ?? [] }
        return Set(result.eaters + result.checks.map(\.userID)).union(request.eaters ?? [])
    }
}

/// Where the Recipes and Plan tabs can go.
enum RecipeRoute: Hashable {
    case recipe(UUID)
    /// From a planned meal.
    case planned(UUID, OpenMeal)
    case job(UUID)
}

/// Owns the household's recipes and the ones being written. It lives as long as the app, so leaving a
/// screen doesn't stop a recipe that is being written.
@MainActor
@Observable
final class RecipesModel {
    private(set) var state: RecipesState = .loading
    /// Most recently edited first.
    private(set) var recipes: [Recipe] = []
    /// Newest first. Finished ones stay until their screen is left, so it can show the result.
    private(set) var jobs: [RecipeJob] = []
    private(set) var pantry: PantrySummary?
    var errorMessage: String?
    /// The Recipes tab's navigation, here so that a toast on another tab can open a recipe.
    var path: [RecipeRoute] = []
    /// The last look at the server failed, or someone's allergies changed since, so a warning may be missing.
    private(set) var mayBeOutdated = false
    /// Everyone's allergies as they were known when the load began that brought these recipes: the server checked them for
    /// at least those. Nil while that isn't known.
    private(set) var checkedFor: [UUID: [String]]?

    /// Who doesn't eat a recipe: left out in New recipe, or with "isn't eating" on the recipe. Only they
    /// are kept, so that someone who joins at any moment counts: nobody left them out. For that day only, so the
    /// next time everyone counts again.
    private struct Away {
        let people: Set<UUID>
        let day: Day
    }
    private var away: [Recipe.ID: Away] = [:]
    /// Who is in the household now.
    @ObservationIgnored var members: () -> Set<UUID> = { [] }
    /// Those who have left it since the app was opened. An older answer may still name them.
    private(set) var gone: Set<UUID> = []
    /// Everyone's as they are stored; nil while that isn't known.
    @ObservationIgnored var allergies: () -> [UUID: [String]]? = { [:] }

    /// The last change asked for on each recipe: running, done or not. Gone once its screen is left.
    private(set) var changes: [Recipe.ID: RecipeChange] = [:]

    /// The last "Add step times" on each variant, until they are there.
    private var stepTimes: [RecipeVariant.ID: StepTimesRequest] = [:]

    /// The last "Work out nutrition" on a recipe and in the plan, until the numbers are there.
    private var nutrition: [NutritionRequest.Place: NutritionRequest] = [:]

    /// The variant picked on each recipe, for as long as the app runs.
    private(set) var selectedVariants: [Recipe.ID: RecipeVariant.ID] = [:]
    /// The variant on the page that is showing, so nothing that arrives meanwhile switches it to another.
    private var shownVariants: [Recipe.ID: RecipeVariant.ID] = [:]
    /// The last tap on a heart, while it is being saved.
    @ObservationIgnored private var hearts: [RecipeVariant.ID: Bool] = [:]

    /// How many servings each variant is shown for, when it isn't the recipe's own number. Kept while the app
    /// runs, so a look at the pantry doesn't lose it.
    private var servings: [RecipeVariant.ID: Int] = [:]

    /// Called when a job ends (written, conflicting or failed) while its screen isn't showing.
    @ObservationIgnored var onFinishedAway: ((RecipeJob) -> Void)?

    /// Called when a job ends while its screen is showing.
    @ObservationIgnored var onFinishedHere: ((RecipeJob) -> Void)?

    /// Like `onFinishedAway`, for a change to a saved recipe.
    @ObservationIgnored var onChangeFinishedAway: ((Recipe, RecipeChange) -> Void)?

    /// The portions of these people together, or of everyone. Nil until the household is known.
    @ObservationIgnored var portions: (Set<UUID>?) -> Int? = { _ in nil }

    private let service: any RecipeService
    /// The saved recipe whose screen is showing.
    @ObservationIgnored private var visibleRecipe: Recipe.ID?
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    /// The job whose screen is showing.
    @ObservationIgnored private var visibleJob: UUID?
    /// Counts sign-outs, so answers that arrive after one are dropped.
    @ObservationIgnored private var resetCount = 0
    /// Counts local changes, so a load that began before one doesn't undo it on screen.
    @ObservationIgnored private var changeCount = 0
    @ObservationIgnored private var order = LoadOrder()
    /// The last look that failed. One that began before it doesn't show that the warnings are up to date.
    @ObservationIgnored private var failedLoad = 0

    init(service: any RecipeService) {
        self.service = service
    }

    /// Jobs the list shows: still being written, failed, or stopped by an allergy.
    var openJobs: [RecipeJob] {
        jobs.filter { job in
            if case .done(let result) = job.status { return result.saved == nil }
            return true
        }
    }

    private var loadFailure: String? { if case .failed(let message) = state { message } else { nil } }
    /// When there is nothing else to show.
    var fullScreenFailure: String? { recipes.isEmpty && jobs.isEmpty ? loadFailure : nil }
    /// Above the recipes that are there although the list couldn't be loaded.
    var rowFailure: String? { fullScreenFailure == nil ? loadFailure : nil }

    private var savedByJobs: [Recipe] {
        jobs.compactMap { job in
            if case .done(let result) = job.status { return result.saved }
            return nil
        }
    }

    func recipe(_ id: Recipe.ID) -> Recipe? { recipes.first { $0.id == id } }
    func recipe(ofVariant id: RecipeVariant.ID) -> Recipe? { recipes.first { $0.variants.contains { $0.id == id } } }
    func job(_ id: RecipeJob.ID) -> RecipeJob? { jobs.first { $0.id == id } }

    func search(_ text: String) -> [Recipe] {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return recipes }
        return recipes.filter { recipe in
            words.allSatisfy { word in
                recipe.title.localizedStandardContains(word)
                    || recipe.variants.contains { variant in
                        variant.current.content.ingredients.contains { $0.name.localizedStandardContains(word) }
                    }
            }
        }
    }

    /// A failed refresh keeps the recipes on screen. False when they may not be up to date after it.
    @discardableResult
    func load() async -> Bool {
        let (generation, changes, number) = (resetCount, changeCount, order.next())
        let writtenBefore = Set(savedByJobs.map(\.id)), asked = allergies()
        do {
            let latest = try await service.recipes()
            guard generation == resetCount else { return false }
            guard !order.isOld(number) else { return true }
            guard changes == changeCount else { return await load() }
            order.show(number)
            // One written while this was loading may be missing from the answer.
            let known = Set(latest.map(\.id)).union(writtenBefore)
            let justWritten = savedByJobs.filter { !known.contains($0.id) }
            recipes = Self.sorted(latest + justWritten)
            checkedFor = asked
            state = .loaded
            errorMessage = nil
            if number > failedLoad { mayBeOutdated = false }
            return true
        } catch {
            guard !Self.isCancellation(error), generation == resetCount else { return false }
            guard !order.isOld(number) else { return true }
            failedLoad = max(failedLoad, number)
            if hasRecipes { mayBeOutdated = true }
            guard state != .loaded else { return false }
            state = .failed(AIFailure(error) == .offline
                ? String(localized: "Needs internet. Check your connection and try again.")
                : String(localized: "Couldn't load your recipes. Try again."))
            return false
        }
    }

    /// Also when the list couldn't be loaded, but one was written.
    private var hasRecipes: Bool { state == .loaded || !recipes.isEmpty }

    /// The checks were made for other allergies: they don't count until the recipes are read again.
    func allergiesChanged() {
        changeCount += 1
        if hasRecipes { mayBeOutdated = true }
    }

    /// Best effort: without it, the screens just don't mention the pantry.
    func loadPantrySummary() async {
        let generation = resetCount
        if let summary = try? await service.pantrySummary(today: Day()), generation == resetCount { pantry = summary }
    }

    /// Starts writing and returns the job, whose screen shows the progress.
    @discardableResult
    func write(_ request: RecipeRequest) -> RecipeJob.ID {
        let job = RecipeJob(id: UUID(), request: forThoseHere(request), allergies: allergies(), status: .writing)
        jobs.insert(job, at: 0)
        run(job.id)
        return job.id
    }

    /// Runs the job again, after a failure or an allergy conflict, with a changed request if given.
    func retry(_ id: RecipeJob.ID, with request: RecipeRequest? = nil) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), jobs[index].status != .writing else { return }
        let request = forThoseHere(request ?? jobs[index].request)
        // Also when someone joined meanwhile, so it is written for them too.
        if request != jobs[index].request {
            giveUp(jobs[index])
            jobs[index].request = request
            jobs[index].call = AICall()
            jobs[index].allergies = allergies()
        }
        jobs[index].status = .writing
        run(id)
    }

    private func forThoseHere(_ request: RecipeRequest) -> RecipeRequest {
        var request = request
        request.eaters = knownPeople.without(request.away)
        return request
    }

    /// The check of a recipe that isn't saved is as old as its answer: the server reads only saved ones again.
    func isOutdated(_ job: RecipeJob) -> Bool {
        guard case .done(let result) = job.status, result.saved == nil else { return false }
        let now = allergies()
        return result.eaters.contains { (now?[$0] ?? []) != (job.allergies?[$0] ?? []) }
    }

    /// Stops the request and forgets it. A recipe that was saved already shows in the list.
    func discard(_ id: RecipeJob.ID) {
        if let job = job(id) { giveUp(job) }
        tasks.removeValue(forKey: id)?.cancel()
        jobs.removeAll { $0.id == id }
        path.removeAll { $0 == .job(id) }
    }

    private func giveUp(_ job: RecipeJob) {
        if job.status == .writing || job.status == .failed(.interrupted) { giveUp(job.call) }
    }

    func giveUp(_ call: AICall) {
        let generation = resetCount
        Task { [weak self, service] in
            if await service.giveUp(call), let self, generation == self.resetCount { await self.load() }
        }
    }

    func delete(_ recipe: Recipe) async {
        let generation = resetCount
        do {
            try await service.delete(recipe: recipe.id)
            guard generation == resetCount else { return }
            changeCount += 1
            recipes.removeAll { $0.id == recipe.id }
            stopChange(of: recipe.id)
            jobs.removeAll { job in
                if case .done(let result) = job.status { return result.saved?.id == recipe.id }
                return false
            }
        } catch {
            guard generation == resetCount, !Self.isCancellation(error) else { return }
            errorMessage = String(localized: "Couldn't delete the recipe. Try again.")
        }
    }

    /// `meal` is the planned meal the recipe is open for, nil anywhere else.
    func servings(of variant: RecipeVariant, meal: OpenMeal? = nil) -> Int {
        meal?.servings(of: variant) ?? servings[variant.id] ?? variant.current.content.servings
    }

    /// Only a number that someone picked on its page.
    func pickedServings(of variant: RecipeVariant) -> Int? { servings[variant.id] }

    func setServings(_ count: Int, of variant: RecipeVariant) {
        servings[variant.id] = count == variant.current.content.servings ? nil : count
    }

    /// The members, with those the server named though this phone hasn't heard of them yet. Empty as long as the
    /// household isn't known.
    var knownPeople: Set<UUID> {
        let known = members()
        guard !known.isEmpty else { return known }
        var named = Set(recipes.flatMap(\.variants).flatMap(\.current.checks).map(\.userID))
        for change in changes.values { named.formUnion(change.people) }
        for job in jobs { named.formUnion(job.people) }
        return known.union(named.subtracting(gone))
    }

    /// From now on everyone counts again, until someone is left out by hand: those who left if they come back, and
    /// the others because the only one who was eating may have left.
    func membersLeft(_ people: Set<UUID>) {
        gone.formUnion(people)
        away = [:]
        // What is being written for the others, or is tried again.
        for index in jobs.indices { jobs[index].request.away = [] }
    }

    func membersJoined(_ people: Set<UUID>) { gone.subtract(people) }

    /// `meal` is whom the planned meal leaves out that the recipe is open for: then only they are. Nil anywhere else,
    /// where it is who was left out of the recipe by hand.
    func leftOut(of recipe: Recipe.ID, meal: Set<UUID>? = nil, today: Day = Day()) -> Set<UUID> {
        if let meal { return meal.subtracting(gone) }
        return away[recipe].flatMap { $0.day == today ? $0.people : nil } ?? []
    }

    /// "Mihai isn't eating". Whoever was left out before stays out.
    func leaveOut(_ person: UUID, of recipe: Recipe.ID, today: Day = Day()) {
        away[recipe] = Away(people: leftOut(of: recipe, today: today).union([person]), day: today)
    }

    /// Undoes `leaveOut`.
    func countEveryone(in recipe: Recipe.ID) { away[recipe] = nil }

    /// Nil for everyone.
    func eaters(of recipe: Recipe.ID, meal: Set<UUID>? = nil, today: Day = Day()) -> Set<UUID>? {
        knownPeople.without(leftOut(of: recipe, meal: meal, today: today))
    }

    /// The variant as it is now, for those who eat it.
    func check(_ variant: RecipeVariant?, of recipe: Recipe.ID, meal: Set<UUID>? = nil, in household: HouseholdInfo?) -> AllergyCheck {
        let checks = variant?.current.checks ?? [], known = knownPeople
        // The variant may be one that isn't among the recipes.
        let everyone = known.isEmpty ? known : known.union(checks.map(\.userID))
        return AllergyCheck(checks, eaters: everyone.without(leftOut(of: recipe, meal: meal)), in: household)
    }

    func versions(of variant: RecipeVariant.ID) async throws -> [RecipeVersion] {
        try await service.versions(of: variant)
    }

    /// Makes an older version the current one again, as a new version. `current` is the one the person sees now.
    /// Throws an `AIFailure`: `changed` when someone else was faster.
    @discardableResult
    func restore(_ version: RecipeVersion, in variant: RecipeVariant.ID, over current: RecipeVersion) async throws -> RecipeVersion {
        let generation = resetCount
        let restored: RecipeVersion
        do {
            restored = try await service.restore(version.id, in: variant, over: current.id)
        } catch {
            let failure = AIFailure(error)
            // It may have been saved, now or by an earlier try, without us hearing of it.
            guard failure == .interrupted || failure == .changed, let versions = try? await service.versions(of: variant) else { throw failure }
            guard let next = versions.first(where: { $0.number == current.number + 1 }), next.content == version.content else {
                if failure == .changed, generation == resetCount { await load() }
                throw failure
            }
            restored = next
        }
        guard generation == resetCount else { return restored }
        show(restored, in: variant, after: current)
        // The change it says is done isn't the last one any more.
        for (recipe, change) in changes where change.variantID == variant && change.unfinishedText == nil {
            changes[recipe] = nil
        }
        return restored
    }

    private func show(_ version: RecipeVersion, in variant: RecipeVariant.ID, after before: RecipeVersion) {
        changeCount += 1
        // "Make it for 8" is about the number on the stepper too.
        if version.content.servings != before.content.servings { servings[variant] = nil }
        for index in recipes.indices {
            guard let place = recipes[index].variants.firstIndex(where: { $0.id == variant }) else { continue }
            // The answer to an older request can be behind. The same version stays too: the server gives an old
            // answer again with the checks from back then, and those here may be newer.
            guard version.number > recipes[index].variants[place].current.number else { continue }
            recipes[index].variants[place].current = version
        }
        recipes = Self.sorted(recipes)
    }

    // MARK: Changing a recipe in place

    /// For the number of servings the person picked.
    func content(of variant: RecipeVariant, meal: OpenMeal? = nil) -> RecipeContent {
        variant.current.content.scaled(to: servings(of: variant, meal: meal))
    }

    /// The change to show on a variant's page: what came of it is only about its own variant.
    func change(on recipe: Recipe.ID, _ variant: RecipeVariant.ID) -> RecipeChange? {
        guard let change = changes[recipe], change.status == .running || change.isAbout(variant) else { return nil }
        return change
    }

    /// Asks for a change to a variant, or for a new variant made from it. One at a time per recipe; what is
    /// there stays as it is until it's done.
    func change(_ recipe: Recipe.ID, _ variant: RecipeVariant, text: String, kind: RecipeChange.Kind = .update, meal: Set<UUID>? = nil) {
        let old = changes[recipe], eaters = eaters(of: recipe, meal: meal)
        guard old?.status != .running else { return }
        if let old, case .failed(let failure) = old.status, failure != .changed, old.kind == kind, old.variantID == variant.id,
            old.text == text, old.request.eaters == eaters {
            // The very same request, whatever the recipe looks like now: it may be its own answer that got lost.
            return start(old)
        }
        if let old { giveUp(old) }
        start(RecipeChange(
            recipeID: recipe, kind: kind, before: variant.current,
            request: RecipeEditRequest(variantID: variant.id, version: variant.current.number, text: text, eaters: eaters),
            call: AICall()))
    }

    private func start(_ change: RecipeChange) {
        changes[change.recipeID] = change
        changes[change.recipeID]?.status = .running
        tasks[change.id] = Task { [weak self] in await self?.run(change) }
    }

    private func giveUp(_ change: RecipeChange) {
        if change.status == .running || change.status == .failed(.interrupted) { giveUp(change.call) }
    }

    /// The same change again, for everyone else: "Mihai isn't eating".
    func retryChange(of recipe: Recipe.ID, leavingOut person: UUID, meal: Set<UUID>? = nil) {
        guard let change = changes[recipe], change.status != .running,
            let variant = self.recipe(recipe)?.variants.first(where: { $0.id == change.variantID })
        else { return }
        leaveOut(person, of: recipe)
        self.change(recipe, variant, text: change.text, kind: change.kind, meal: meal?.union([person]))
    }

    /// Stops the change. A version that was saved already shows.
    func stopChange(of recipe: Recipe.ID) {
        guard let change = changes.removeValue(forKey: recipe) else { return }
        giveUp(change)
        tasks.removeValue(forKey: change.id)?.cancel()
    }

    /// Brings back the recipe from before the last change, as a new version. Nil when that worked.
    func undoChange(of recipe: Recipe.ID) async -> AIFailure? {
        guard let change = changes[recipe], case .updated(let after, let before, _) = change.status else { return nil }
        do {
            try await restore(before, in: change.variantID, over: after)
            return nil
        } catch {
            return AIFailure(error)
        }
    }

    private func run(_ change: RecipeChange) async {
        let generation = resetCount
        var status: RecipeChange.Status
        do {
            status = try await send(change, generation: generation)
        } catch {
            if Task.isCancelled || Self.isCancellation(error) { return }
            let failure = AIFailure(error)
            status = .failed(failure)
            // Someone else changed the recipe, or this was saved without us hearing of it.
            if failure == .changed || failure.mayHaveSaved { await load() }
        }
        guard generation == resetCount, changes[change.recipeID]?.id == change.id else { return }
        tasks[change.id] = nil
        changes[change.recipeID]?.status = status
        if case .added(let variant) = status { selectedVariants[change.recipeID] = variant.id }
        if visibleRecipe != change.recipeID, let recipe = recipe(change.recipeID), let done = changes[change.recipeID] {
            onChangeFinishedAway?(recipe, done)
        }
    }

    /// A version or variant that was saved is shown even if the cook stopped waiting for it.
    private func send(_ change: RecipeChange, generation: Int) async throws -> RecipeChange.Status {
        switch change.kind {
        case .update:
            let result = try await service.edit(change.request, change.call)
            guard generation == resetCount else { throw CancellationError() }
            guard let version = result.version else { return .conflict(result.checks, eaters: result.eaters) }
            try await loadBeforeShowing(generation)
            show(version, in: change.variantID, after: change.before)
            return .updated(version, before: change.before, result.highlights)
        case .variant:
            let result = try await service.makeVariant(change.request, change.call)
            guard generation == resetCount else { throw CancellationError() }
            guard let variant = result.variant else { return .conflict(result.checks, eaters: result.eaters) }
            let isFresh = try await loadBeforeShowing(generation)
            // It was read after this was saved, so someone has deleted it since: the answer to a repeated request.
            if isFresh, recipe(ofVariant: variant.id) == nil { throw AIFailure.changed }
            edit(change.recipeID) { recipe in
                if !recipe.variants.contains(where: { $0.id == variant.id }) { recipe.variants.append(variant) }
            }
            return .added(variant)
        }
    }

    // MARK: For someone who eats separately

    enum Written: Equatable {
        case saved(RecipeVariant.ID)
        /// It breaks an allergy of theirs, so it isn't.
        case conflict([MemberCheck])
    }

    /// Has a variant of a dish written for these people. The sheet that asks waits for it, so nothing else says how it went.
    func writeVariant(of variant: RecipeVariant, text: String, for people: Set<UUID>, _ call: AICall) async throws -> Written {
        try await writing { generation in
            let result = try await self.service.makeVariant(
                RecipeEditRequest(variantID: variant.id, version: variant.current.number, text: text, eaters: people), call)
            guard let new = result.variant else { return .conflict(result.checks) }
            try await self.loadBeforeShowing(generation)
            return .saved(new.id)
        }
    }

    /// The same for a new recipe.
    func writeRecipe(_ text: String, for people: Set<UUID>, _ call: AICall) async throws -> Written {
        try await writing { generation in
            let request = RecipeRequest(text: text, servings: self.portions(people) ?? max(people.count, 1), away: self.knownPeople.subtracting(people), eaters: people)
            let result = try await self.service.generate(request, call)
            guard let new = result.saved?.variants.first else { return .conflict(result.checks) }
            try await self.loadBeforeShowing(generation)
            return .saved(new.id)
        }
    }

    private func writing(_ write: (_ generation: Int) async throws -> Written) async throws -> Written {
        let generation = resetCount
        do {
            let written = try await write(generation)
            // Someone deleted it since: the answer to a repeated request. Only a fresh list can tell.
            if case .saved(let id) = written, !mayBeOutdated, recipe(ofVariant: id) == nil { throw AIFailure.changed }
            return written
        } catch {
            guard generation == resetCount else { throw CancellationError() }
            let failure = AIFailure(error)
            // Someone else changed the recipe, or this was saved without us hearing of it.
            if !Self.isCancellation(error), failure == .changed || failure.mayHaveSaved { await load() }
            throw error
        }
    }

    /// The server gives the answer to a repeated request again as it was, for a day, and allergies can have changed
    /// since. So what it checks now goes first, and when that can't be read, the warnings may be out of date.
    @discardableResult
    private func loadBeforeShowing(_ generation: Int) async throws -> Bool {
        let isFresh = await load()
        guard generation == resetCount else { throw CancellationError() }
        if !isFresh { (mayBeOutdated, checkedFor) = (true, [:]) }
        return isFresh
    }

    private func edit(_ id: Recipe.ID, _ change: (inout Recipe) -> Void) {
        changeCount += 1
        guard let index = recipes.firstIndex(where: { $0.id == id }) else { return }
        change(&recipes[index])
        recipes = Self.sorted(recipes)
    }

    // MARK: Step times

    /// Nil when nobody asked for the times of the version that is there now.
    func stepTimesRequest(of variant: RecipeVariant) -> StepTimesRequest? {
        stepTimes[variant.id].flatMap { $0.version == variant.current.id ? $0 : nil }
    }

    /// Has times added to the version on screen. What came of it, in words; nil when there is nothing to say.
    @discardableResult
    func addStepTimes(to variant: RecipeVariant) async -> String? {
        let old = stepTimesRequest(of: variant)
        guard variant.current.times == nil, old == nil || old?.failure != nil else { return nil }
        let request = StepTimesRequest(version: variant.current.id, call: old?.call ?? AICall())
        stepTimes[variant.id] = request
        let generation = resetCount
        var failure: AIFailure?
        do {
            let timed = try await service.addStepTimes(to: variant.id, version: variant.current.number, request.call)
            guard generation == resetCount else { return nil }
            // Someone may have changed the recipe meanwhile, and then the answer is the version from before.
            await load()
            guard generation == resetCount else { return nil }
            show(timesOf: timed, in: variant.id)
        } catch {
            guard generation == resetCount else { return nil }
            failure = AIFailure(error)
            if failure == .changed || failure?.mayHaveSaved == true { await load() }
            guard generation == resetCount else { return nil }
        }
        // Only while it is still about the last tap.
        guard stepTimes[variant.id]?.call == request.call else { return nil }
        let now = recipe(ofVariant: variant.id)?.variants.first { $0.id == variant.id }?.current
        guard now?.id == variant.current.id, now?.times == nil, let failure else {
            stepTimes[variant.id] = nil
            return now?.times == nil ? failure?.explanationOfTimes : String(localized: "The steps have times now")
        }
        stepTimes[variant.id]?.failure = failure
        return failure.explanationOfTimes
    }

    /// Only the times: the checks here may be newer than those of an answer that is given again.
    private func show(timesOf version: RecipeVersion, in variant: RecipeVariant.ID) {
        changeCount += 1
        for index in recipes.indices {
            guard let place = recipes[index].variants.firstIndex(where: { $0.id == variant }),
                recipes[index].variants[place].current.number == version.number
            else { continue }
            recipes[index].variants[place].current.times = version.times
        }
    }

    // MARK: Nutrition

    /// The versions here that the AI can still tell something about, as many as fit in one request.
    func openNutrition(of variants: [RecipeVariant]) -> [RecipeVersion.ID] {
        let open = Set(variants.map(\.current).filter { $0.nutrition?.canAsk == true }.map(\.id))
        return Array(open.sorted { $0.uuidString < $1.uuidString }.prefix(NutritionRequest.maxVersions))
    }

    /// What to show in a place about these versions. While it runs, what was tapped in another place shows here too, so
    /// that the same foods aren't asked about twice.
    func nutritionRequest(_ place: NutritionRequest.Place, for versions: [RecipeVersion.ID]) -> NutritionRequest? {
        guard !versions.isEmpty else { return nil }
        // The numbers of the others may be there by now. One that was changed since isn't asked about again.
        let own = nutrition[place].flatMap { own in
            Set(versions).isSubset(of: own.versions) && current(own.versions).count == own.versions.count ? own : nil
        }
        // One that runs comes first, wherever it was tapped: "Try again" next to it would pay for the same foods again.
        let wanted = Set(versions).union(own?.versions ?? [])
        return nutrition.values.first { $0.status == .running && !wanted.isDisjoint(with: $0.versions) } ?? own
    }

    /// Only ever on a tap. The rest is asked for as long as fewer foods are open each time: the AI may skip some every
    /// time. What came of it, in words; nil when there is nothing to say.
    @discardableResult
    func workOutNutrition(_ place: NutritionRequest.Place, for versions: [RecipeVersion.ID]) async -> String? {
        let old = nutritionRequest(place, for: versions)
        guard !versions.isEmpty, old?.status != .running else { return nil }
        // Only a call that failed is made again as it was.
        var request = old.flatMap { $0.status == .partly ? nil : $0 } ?? NutritionRequest(versions: versions)
        request.status = .running
        let generation = resetCount, asked = request.versions
        var left = Int.max, status: NutritionRequest.Status?
        while status == nil {
            nutrition[place] = request
            let before = current(request.versions)
            do {
                let answer = try await service.nutrition(of: request.versions, request.call)
                guard generation == resetCount else { return nil }
                // The list has the newest numbers; those of an answer that is given again may be older.
                if await !load(), generation == resetCount { show(answer) }
                guard generation == resetCount, nutrition[place]?.call == request.call else { return nil }
                // Not again for a version somebody changed meanwhile.
                let after = current(request.versions), open = after.filter { $0.nutrition?.canAsk == true }.map(\.id)
                let stayed = Set(after.map(\.id))
                // The server doesn't count a weight that nobody is asked about any more, so its number alone may look
                // like progress when there was none.
                let isLess = openFoods(in: after) < openFoods(in: before.filter { stayed.contains($0.id) })
                if answer.left == 0 || answer.left >= left || !isLess || open.isEmpty {
                    status = .partly
                } else {
                    (left, request) = (answer.left, NutritionRequest(versions: open))
                }
            } catch {
                guard generation == resetCount, nutrition[place]?.call == request.call else { return nil }
                let failure = AIFailure(error)
                if failure == .changed || failure.mayHaveSaved { await load() }
                guard generation == resetCount, nutrition[place]?.call == request.call else { return nil }
                status = .failed(failure)
            }
        }
        // Someone else may have got them meanwhile, or changed the recipes.
        guard let status, isOpen(request.versions) else {
            nutrition[place] = nil
            let done = current(asked)
            guard done.isEmpty else { return NutritionText.outcome(of: done) }
            return if case .failed(let failure) = status { failure.explanationOfNutrition } else { nil }
        }
        request.status = status
        nutrition[place] = request
        return if case .failed(let failure) = status { failure.explanationOfNutrition } else { NutritionText.partly }
    }

    /// Estimates that are there already stay.
    func stopNutrition(_ call: AICall) {
        guard let place = nutrition.first(where: { $0.value.call == call })?.key else { return }
        nutrition[place] = nil
        giveUp(call)
    }

    private func current(_ versions: [RecipeVersion.ID]) -> [RecipeVersion] {
        recipes.flatMap(\.variants).map(\.current).filter { versions.contains($0.id) }
    }

    private func isOpen(_ versions: [RecipeVersion.ID]) -> Bool { current(versions).contains { $0.nutrition?.canAsk == true } }

    private func openFoods(in versions: [RecipeVersion]) -> Int {
        versions.reduce(into: Set<String>()) { $0.formUnion($1.nutrition?.open(in: $1.content) ?? []) }.count
    }

    private func show(_ answer: NutritionAnswer) {
        changeCount += 1
        for index in recipes.indices {
            for place in recipes[index].variants.indices {
                let version = recipes[index].variants[place].current
                guard let nutrition = answer.versions[version.id], nutrition.fits(version.content) else { continue }
                recipes[index].variants[place].current.nutrition = nutrition
            }
        }
    }

    // MARK: Variants

    /// The variant that shows when the recipe is opened: the one picked last, else a favourite, else the first.
    func selectedVariant(of recipe: Recipe) -> RecipeVariant? {
        recipe.variants.first { $0.id == selectedVariants[recipe.id] }
            ?? recipe.variants.first { $0.id == shownVariants[recipe.id] }
            ?? recipe.variants.first(where: \.isFavourite) ?? recipe.variants.first
    }

    func select(_ variant: RecipeVariant.ID, of recipe: Recipe.ID) { selectedVariants[recipe] = variant }

    /// Marks or unmarks a variant. False when it couldn't be saved; the heart is as it was then. Quick taps are
    /// saved one after the other, the last one last.
    func setFavourite(_ isFavourite: Bool, _ variant: RecipeVariant.ID, of recipe: Recipe.ID) async -> Bool {
        let set = { (value: Bool) in
            self.edit(recipe) { recipe in
                guard let place = recipe.variants.firstIndex(where: { $0.id == variant }) else { return }
                recipe.variants[place].isFavourite = value
            }
        }
        let generation = resetCount
        set(isFavourite)
        // The save that is running picks this one up.
        guard hearts.updateValue(isFavourite, forKey: variant) == nil else { return true }
        defer { if generation == resetCount { hearts[variant] = nil } }
        var stored = !isFavourite
        while generation == resetCount, let wanted = hearts[variant], wanted != stored {
            do {
                try await service.setFavourite(wanted, variant: variant)
                stored = wanted
            } catch {
                if generation == resetCount { set(stored) }
                return false
            }
            // Again: a refresh may have read the old one meanwhile.
            if generation == resetCount { set(hearts[variant] ?? stored) }
        }
        return true
    }

    /// From the list: unmarks every variant of a favourite, or marks the variant that opens.
    func toggleFavourite(_ recipe: Recipe) async -> Bool {
        let favourites = recipe.variants.filter(\.isFavourite).map(\.id)
        guard !favourites.isEmpty else {
            guard let variant = selectedVariant(of: recipe) else { return false }
            return await setFavourite(true, variant.id, of: recipe.id)
        }
        var worked = true
        for id in favourites where await !setFavourite(false, id, of: recipe.id) { worked = false }
        return worked
    }

    /// False when it couldn't be saved; the old name is back then.
    func rename(_ variant: RecipeVariant, of recipe: Recipe.ID, to name: String) async -> Bool {
        let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(RecipeVariant.maxNameLength))
        guard !name.isEmpty, name != variant.name else { return true }
        let set = { (name: String) in
            self.edit(recipe) { recipe in
                guard let place = recipe.variants.firstIndex(where: { $0.id == variant.id }) else { return }
                recipe.variants[place].name = name
            }
        }
        let generation = resetCount
        set(name)
        do {
            try await service.rename(variant: variant.id, to: name)
            // Again: a refresh may have read the old one meanwhile.
            if generation == resetCount { set(name) }
            return true
        } catch {
            if generation == resetCount { set(variant.name) }
            return false
        }
    }

    enum Deletion { case done, failed, isLast }

    /// A recipe keeps at least one variant, also when someone else has just deleted the others.
    func delete(_ variant: RecipeVariant, of recipe: Recipe.ID) async -> Deletion {
        guard let variants = self.recipe(recipe)?.variants, variants.count > 1 else { return .isLast }
        let generation = resetCount
        do {
            try await service.delete(variant: variant.id)
        } catch where error.isRefusal(.lastVariant) {
            if generation == resetCount { await load() }
            return .isLast
        } catch {
            return .failed
        }
        guard generation == resetCount else { return .done }
        if changes[recipe]?.isAbout(variant.id) == true { stopChange(of: recipe) }
        edit(recipe) { recipe in recipe.variants.removeAll { $0.id == variant.id } }
        return .done
    }

    // MARK: Photos

    /// Every photo of the recipes, for the phone to keep no others.
    var photos: Set<UUID> {
        Set(recipes.compactMap(\.coverPhoto) + recipes.flatMap(\.variants).flatMap { [$0.coverPhoto].compactMap(\.self) + $0.current.photos.map(\.id) })
    }

    /// Everything that shows this photo. Each version takes over the photos of the one before, so the current ones are enough.
    func uses(of photo: UUID) -> Set<PhotoUse> {
        var uses: Set<PhotoUse> = []
        for recipe in recipes {
            if recipe.coverPhoto == photo { uses.insert(.cover(.recipe(recipe.id))) }
            for variant in recipe.variants {
                if variant.coverPhoto == photo { uses.insert(.cover(.variant(variant.id, of: recipe.id))) }
                if variant.current.photos.contains(where: { $0.id == photo }) { uses.insert(.steps(variant.id)) }
            }
        }
        return uses
    }

    /// How many photos nothing but this variant shows: they go with it.
    func photosOnly(in variant: RecipeVariant, of recipe: Recipe.ID) -> Int {
        let own: Set<PhotoUse> = [.cover(.variant(variant.id, of: recipe)), .steps(variant.id)]
        return Set([variant.coverPhoto].compactMap(\.self) + variant.current.photos.map(\.id)).filter { uses(of: $0).isSubset(of: own) }.count
    }

    /// Whether the recipe or variant is still there.
    func has(_ place: CoverPlace) -> Bool {
        switch place {
        case .recipe(let id): recipe(id) != nil
        case .variant(let id, let recipe): self.recipe(recipe)?.variants.contains { $0.id == id } ?? false
        }
    }

    func coverPhoto(at place: CoverPlace) -> UUID? {
        switch place {
        case .recipe(let id): recipe(id)?.coverPhoto
        case .variant(let id, let recipe): self.recipe(recipe)?.variants.first { $0.id == id }?.coverPhoto
        }
    }

    /// As the server has it now.
    func show(coverPhoto photo: UUID?, at place: CoverPlace) {
        edit(place.recipe) { recipe in
            switch place {
            case .recipe: recipe.coverPhoto = photo
            case .variant(let id, _):
                guard let index = recipe.variants.firstIndex(where: { $0.id == id }) else { return }
                recipe.variants[index].coverPhoto = photo
            }
        }
    }

    /// False when they belong to a version that isn't here yet.
    func show(_ photos: VariantPhotos, on variant: RecipeVariant.ID) -> Bool {
        guard let recipe = recipe(ofVariant: variant), let index = recipe.variants.firstIndex(where: { $0.id == variant }),
            recipe.variants[index].current.id == photos.version
        else { return false }
        edit(recipe.id) { recipe in
            recipe.variants[index].current.photos = photos.photos
            recipe.variants[index].coverPhoto = photos.cover
        }
        return true
    }

    func show(caption: String?, of photo: UUID) {
        editPhotos { photos in
            for index in photos.indices where photos[index].id == photo { photos[index].caption = caption }
        }
    }

    /// Someone deleted it, everywhere.
    func forget(photo: UUID) {
        editPhotos { $0.removeAll { $0.id == photo } }
        for index in recipes.indices {
            if recipes[index].coverPhoto == photo { recipes[index].coverPhoto = nil }
            for place in recipes[index].variants.indices where recipes[index].variants[place].coverPhoto == photo { recipes[index].variants[place].coverPhoto = nil }
        }
    }

    private func editPhotos(_ change: (inout [StepPhoto]) -> Void) {
        changeCount += 1
        for index in recipes.indices {
            for place in recipes[index].variants.indices { change(&recipes[index].variants[place].current.photos) }
        }
    }

    /// How many photos have no step any more since the last change to this variant.
    func photosWithoutStep(in variant: RecipeVariant, of recipe: Recipe.ID) -> Int {
        guard let change = changes[recipe], change.variantID == variant.id, case .updated(_, let before, _) = change.status else { return 0 }
        let placed = Set(before.photos.filter { $0.step != nil }.map(\.id))
        return variant.current.photos.count { $0.step == nil && placed.contains($0.id) }
    }

    func recipeAppeared(_ id: Recipe.ID) {
        visibleRecipe = id
        shownVariants[id] = recipe(id).flatMap(selectedVariant)?.id
    }

    /// What a finished change says goes when the cook leaves; one that is still running goes on.
    func recipeDisappeared(_ id: Recipe.ID) {
        if visibleRecipe == id { visibleRecipe = nil }
        shownVariants[id] = nil
        if let change = changes[id], change.unfinishedText == nil { changes[id] = nil }
    }

    func jobAppeared(_ id: RecipeJob.ID) { visibleJob = id }

    /// Leaving a finished recipe's screen ends the job; from then on it is a recipe like any other.
    func jobDisappeared(_ id: RecipeJob.ID) {
        if visibleJob == id { visibleJob = nil }
        if !path.contains(.job(id)), case .done(let result) = job(id)?.status, result.saved != nil {
            jobs.removeAll { $0.id == id }
        }
    }

    /// Back to the start when the person signs out.
    func reset() {
        resetCount += 1
        tasks.values.forEach { $0.cancel() }
        tasks = [:]
        state = .loading
        recipes = []
        jobs = []
        pantry = nil
        errorMessage = nil
        (mayBeOutdated, checkedFor) = (false, nil)
        path = []
        away = [:]
        gone = []
        changes = [:]
        stepTimes = [:]
        nutrition = [:]
        selectedVariants = [:]
        shownVariants = [:]
        hearts = [:]
        visibleRecipe = nil
        servings = [:]
        visibleJob = nil
    }

    private func run(_ id: RecipeJob.ID) {
        guard let job = job(id) else { return }
        let generation = resetCount
        tasks[id] = Task { [weak self, service] in
            let status: RecipeJob.Status
            do {
                let result = try await service.generate(job.request, job.call)
                if result.saved != nil { try await self?.loadBeforeShowing(generation) }
                status = .done(result)
            } catch {
                if Task.isCancelled || Self.isCancellation(error) { return }
                let failure = AIFailure(error)
                status = .failed(failure)
                // It may be in the list already, without us hearing of it.
                if failure.mayHaveSaved, let self, generation == self.resetCount { await self.load() }
            }
            if !Task.isCancelled { self?.finish(id, status) }
        }
    }

    private func finish(_ id: RecipeJob.ID, _ status: RecipeJob.Status) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        tasks[id] = nil
        jobs[index].status = status
        if case .done(let result) = status, let saved = result.saved {
            // The one that was just read has the newest checks.
            if recipe(saved.id) == nil { recipes = Self.sorted(recipes + [saved]) }
            away[saved.id] = Away(people: jobs[index].request.away, day: Day())
        }
        if visibleJob == id { onFinishedHere?(jobs[index]) } else { onFinishedAway?(jobs[index]) }
    }

    /// For tests: waits until nothing is being written.
    func waitForJobs() async {
        for task in tasks.values { await task.value }
    }

    private static func sorted(_ recipes: [Recipe]) -> [Recipe] {
        recipes.sorted { $0.editedAt > $1.editedAt }
    }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
}
