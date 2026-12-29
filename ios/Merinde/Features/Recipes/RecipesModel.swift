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
    var status: Status
}

/// Where the Recipes tab can go.
enum RecipeRoute: Hashable {
    case recipe(UUID)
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

    /// Who eats a recipe, when that isn't everyone: picked in New recipe, in the plan, or with "isn't eating"
    /// on the recipe. For that day only, so the next time everyone counts again.
    private struct Eaters {
        let people: Set<UUID>
        /// Who was in the household then. Someone who joined later wasn't left out by anyone, so they count.
        let members: Set<UUID>
        let day: Day
    }
    private var eaters: [Recipe.ID: Eaters] = [:]
    /// Who is in the household now.
    @ObservationIgnored var members: () -> Set<UUID> = { [] }

    /// The last change asked for on each recipe: running, done or not. Gone once its screen is left.
    private(set) var changes: [Recipe.ID: RecipeChange] = [:]

    /// The variant picked on each recipe, for as long as the app runs.
    private(set) var selectedVariants: [Recipe.ID: RecipeVariant.ID] = [:]

    /// How many servings each variant is shown for, when it isn't the recipe's own number. Kept while the app
    /// runs, so a look at the pantry doesn't lose it.
    private var servings: [RecipeVariant.ID: Int] = [:]

    /// Called when a job ends (written, conflicting or failed) while its screen isn't showing.
    @ObservationIgnored var onFinishedAway: ((RecipeJob) -> Void)?

    /// The same for a change to a saved recipe.
    @ObservationIgnored var onChangeFinishedAway: ((Recipe, RecipeChange) -> Void)?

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

    /// A failed refresh keeps the recipes on screen.
    func load() async {
        let (generation, changes) = (resetCount, changeCount)
        let writtenBefore = Set(savedByJobs.map(\.id))
        do {
            let latest = try await service.recipes()
            guard generation == resetCount else { return }
            guard changes == changeCount else { return await load() }
            // One written while this was loading may be missing from the answer.
            let known = Set(latest.map(\.id)).union(writtenBefore)
            let justWritten = savedByJobs.filter { !known.contains($0.id) }
            recipes = Self.sorted(latest + justWritten)
            state = .loaded
            errorMessage = nil
            mayBeOutdated = false
        } catch {
            guard !Self.isCancellation(error), generation == resetCount else { return }
            guard state != .loaded else { return mayBeOutdated = true }
            state = .failed(AIFailure(error) == .offline
                ? String(localized: "Needs internet. Check your connection and try again.")
                : String(localized: "Couldn't load your recipes. Try again."))
        }
    }

    /// The checks were made for other allergies: they don't count until the recipes are read again.
    func allergiesChanged() {
        changeCount += 1
        if state == .loaded { mayBeOutdated = true }
    }

    /// Best effort: without it, the screens just don't mention the pantry.
    func loadPantrySummary() async {
        let generation = resetCount
        if let summary = try? await service.pantrySummary(today: Day()), generation == resetCount { pantry = summary }
    }

    /// Starts writing and returns the job, whose screen shows the progress.
    @discardableResult
    func write(_ request: RecipeRequest) -> RecipeJob.ID {
        let job = RecipeJob(id: UUID(), request: request, status: .writing)
        jobs.insert(job, at: 0)
        run(job.id)
        return job.id
    }

    /// Runs the job again, after a failure or an allergy conflict, with a changed request if given.
    func retry(_ id: RecipeJob.ID, with request: RecipeRequest? = nil) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), jobs[index].status != .writing else { return }
        if let request, request != jobs[index].request {
            giveUp(jobs[index])
            jobs[index].request = request
            jobs[index].call = AICall()
        }
        jobs[index].status = .writing
        run(id)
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

    private func giveUp(_ call: AICall) {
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

    func servings(of variant: RecipeVariant) -> Int { servings[variant.id] ?? variant.current.content.servings }

    func setServings(_ count: Int, of variant: RecipeVariant) {
        servings[variant.id] = count == variant.current.content.servings ? nil : count
    }

    /// Nil for everyone.
    func setEaters(_ people: Set<UUID>?, of recipe: Recipe.ID, today: Day = Day()) {
        eaters[recipe] = people.map { Eaters(people: $0, members: members(), day: today) }
    }

    /// Nil for everyone.
    func eaters(of recipe: Recipe.ID, today: Day = Day()) -> Set<UUID>? { eaters(of: recipe, among: members(), today: today) }

    private func eaters(of recipe: Recipe.ID, among members: Set<UUID>, today: Day = Day()) -> Set<UUID>? {
        guard let eaters = eaters[recipe], eaters.day == today else { return nil }
        return eaters.members.isEmpty ? eaters.people : eaters.people.union(members.subtracting(eaters.members))
    }

    /// The variant as it is now, for those who eat it.
    func check(_ variant: RecipeVariant?, of recipe: Recipe.ID, in household: HouseholdInfo?) -> AllergyCheck {
        let checks = variant?.current.checks ?? []
        // The server may know someone this phone hasn't heard of yet.
        return AllergyCheck(checks, eaters: eaters(of: recipe, among: members().union(checks.map(\.userID))), in: household)
    }

    func versions(of variant: RecipeVariant.ID) async throws -> [RecipeVersion] {
        try await service.versions(of: variant)
    }

    /// Makes an older version the current one again, as a new version. `current` is the one the person sees now.
    @discardableResult
    func restore(_ version: RecipeVersion, in variant: RecipeVariant.ID, over current: RecipeVersion) async throws -> RecipeVersion {
        let generation = resetCount
        let restored = try await service.restore(version.id, in: variant, over: current.id)
        guard generation == resetCount else { return restored }
        show(restored, in: variant)
        // The change it says is done isn't the last one any more.
        for (recipe, change) in changes where change.variantID == variant && change.unfinishedText == nil {
            changes[recipe] = nil
        }
        return restored
    }

    private func show(_ version: RecipeVersion, in variant: RecipeVariant.ID) {
        changeCount += 1
        for index in recipes.indices {
            guard let place = recipes[index].variants.firstIndex(where: { $0.id == variant }) else { continue }
            // The answer to an older request can be behind.
            guard version.number >= recipes[index].variants[place].current.number else { continue }
            recipes[index].variants[place].current = version
        }
        recipes = Self.sorted(recipes)
    }

    // MARK: Changing a recipe in place

    /// Asks for a change to a variant, or for a new variant made from it. One at a time per recipe; what is
    /// there stays as it is until it's done.
    func change(_ recipe: Recipe.ID, _ variant: RecipeVariant, text: String, kind: RecipeChange.Kind = .update) {
        let old = changes[recipe]
        guard old?.status != .running else { return }
        if let old, case .failed(let failure) = old.status, failure != .changed, old.kind == kind, old.variantID == variant.id,
            old.text == text, old.request.eaters == eaters(of: recipe) {
            // The very same request, whatever the recipe looks like now: it may be its own answer that got lost.
            return start(old)
        }
        if let old { giveUp(old) }
        start(RecipeChange(
            recipeID: recipe, kind: kind, before: variant.current,
            request: RecipeEditRequest(variantID: variant.id, version: variant.current.number, text: text, eaters: eaters(of: recipe)),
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

    /// The same change again, for other people: "Mihai isn't eating".
    func retryChange(of recipe: Recipe.ID, eaters people: Set<UUID>) {
        guard let change = changes[recipe], change.status != .running,
            let variant = self.recipe(recipe)?.variants.first(where: { $0.id == change.variantID })
        else { return }
        setEaters(people, of: recipe)
        self.change(recipe, variant, text: change.text, kind: change.kind)
    }

    /// Stops the change. A version that was saved already shows.
    func stopChange(of recipe: Recipe.ID) {
        guard let change = changes.removeValue(forKey: recipe) else { return }
        giveUp(change)
        tasks.removeValue(forKey: change.id)?.cancel()
    }

    /// Brings back the recipe from before the last change, as a new version. False when that failed.
    func undoChange(of recipe: Recipe.ID) async -> Bool {
        guard let change = changes[recipe], case .updated(let after, let before, _) = change.status else { return true }
        do {
            try await restore(before, in: change.variantID, over: after)
            return true
        } catch {
            return false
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
            if failure == .changed || failure == .interrupted { await load() }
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
            show(version, in: change.variantID)
            return .updated(version, before: change.before, result.highlights)
        case .variant:
            let result = try await service.makeVariant(change.request, change.call)
            guard generation == resetCount else { throw CancellationError() }
            guard let variant = result.variant else { return .conflict(result.checks, eaters: result.eaters) }
            edit(change.recipeID) { recipe in
                if !recipe.variants.contains(where: { $0.id == variant.id }) { recipe.variants.append(variant) }
            }
            return .added(variant)
        }
    }

    private func edit(_ id: Recipe.ID, _ change: (inout Recipe) -> Void) {
        changeCount += 1
        guard let index = recipes.firstIndex(where: { $0.id == id }) else { return }
        change(&recipes[index])
        recipes = Self.sorted(recipes)
    }

    // MARK: Variants

    /// The variant that shows when the recipe is opened: the one picked last, else a favourite, else the first.
    func selectedVariant(of recipe: Recipe) -> RecipeVariant? {
        recipe.variants.first { $0.id == selectedVariants[recipe.id] }
            ?? recipe.variants.first(where: \.isFavourite) ?? recipe.variants.first
    }

    func select(_ variant: RecipeVariant.ID, of recipe: Recipe.ID) { selectedVariants[recipe] = variant }

    /// Marks or unmarks a variant. False when it couldn't be saved; the heart is as it was then.
    func setFavourite(_ isFavourite: Bool, _ variant: RecipeVariant.ID, of recipe: Recipe.ID) async -> Bool {
        let set = { (value: Bool) in
            self.edit(recipe) { recipe in
                guard let place = recipe.variants.firstIndex(where: { $0.id == variant }) else { return }
                recipe.variants[place].isFavourite = value
            }
        }
        let generation = resetCount
        set(isFavourite)
        do {
            try await service.setFavourite(isFavourite, variant: variant)
            return true
        } catch {
            if generation == resetCount { set(!isFavourite) }
            return false
        }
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
            return true
        } catch {
            if generation == resetCount { set(variant.name) }
            return false
        }
    }

    /// False when it couldn't be deleted. A recipe keeps at least one variant.
    func delete(_ variant: RecipeVariant, of recipe: Recipe.ID) async -> Bool {
        guard let variants = self.recipe(recipe)?.variants, variants.count > 1 else { return false }
        do {
            try await service.delete(variant: variant.id)
        } catch {
            return false
        }
        if changes[recipe]?.isAbout(variant.id) == true { stopChange(of: recipe) }
        edit(recipe) { recipe in recipe.variants.removeAll { $0.id == variant.id } }
        return true
    }

    func recipeAppeared(_ id: Recipe.ID) { visibleRecipe = id }

    /// What a finished change says goes when the cook leaves; one that is still running goes on.
    func recipeDisappeared(_ id: Recipe.ID) {
        if visibleRecipe == id { visibleRecipe = nil }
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
        mayBeOutdated = false
        path = []
        eaters = [:]
        changes = [:]
        selectedVariants = [:]
        visibleRecipe = nil
        servings = [:]
        visibleJob = nil
    }

    private func run(_ id: RecipeJob.ID) {
        guard let job = job(id) else { return }
        tasks[id] = Task { [weak self, service] in
            let status: RecipeJob.Status
            do {
                status = .done(try await service.generate(job.request, job.call))
            } catch {
                if Task.isCancelled || Self.isCancellation(error) { return }
                status = .failed(AIFailure(error))
            }
            if !Task.isCancelled { self?.finish(id, status) }
        }
    }

    private func finish(_ id: RecipeJob.ID, _ status: RecipeJob.Status) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        tasks[id] = nil
        jobs[index].status = status
        if case .done(let result) = status, let saved = result.saved {
            recipes = Self.sorted(recipes.filter { $0.id != saved.id } + [saved])
            setEaters(jobs[index].request.eaters, of: saved.id)
        }
        if visibleJob != id { onFinishedAway?(jobs[index]) }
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
