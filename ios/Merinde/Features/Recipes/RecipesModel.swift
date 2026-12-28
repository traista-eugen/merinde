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
    /// Who eats a recipe, when that isn't everyone: picked in New recipe, or with "isn't eating" on the
    /// recipe. Kept only while the app runs, so the next time everyone counts again.
    private(set) var eaters: [Recipe.ID: Set<UUID>] = [:]

    /// The last change asked for on each recipe: running, done or not. Gone once its screen is left.
    private(set) var changes: [Recipe.ID: RecipeChange] = [:]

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
        } catch {
            guard !Self.isCancellation(error), generation == resetCount else { return }
            let message = AIFailure(error) == .offline
                ? String(localized: "Needs internet. Check your connection and try again.")
                : String(localized: "Couldn't load your recipes. Try again.")
            if state == .loaded { errorMessage = message } else { state = .failed(message) }
        }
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
        if let request { jobs[index].request = request }
        jobs[index].status = .writing
        run(id)
    }

    /// Stops waiting and forgets the request. If the backend was about to save, the recipe still shows up
    /// at the next refresh.
    func discard(_ id: RecipeJob.ID) {
        tasks.removeValue(forKey: id)?.cancel()
        jobs.removeAll { $0.id == id }
        path.removeAll { $0 == .job(id) }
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
    func setEaters(_ people: Set<UUID>?, of recipe: Recipe.ID) { eaters[recipe] = people }

    /// Those of `people` who eat this recipe.
    func eating(_ recipe: Recipe.ID, of people: [AllergyCheck.Person]) -> [AllergyCheck.Person] {
        guard let chosen = eaters[recipe] else { return people }
        return people.filter { chosen.contains($0.id) }
    }

    func versions(of variant: RecipeVariant.ID) async throws -> [RecipeVersion] {
        try await service.versions(of: variant)
    }

    /// Makes an older version the current one again, as a new version.
    @discardableResult
    func restore(_ version: RecipeVersion, in variant: RecipeVariant.ID) async throws -> RecipeVersion {
        let generation = resetCount
        let restored = try await service.restore(version)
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
            recipes[index].variants[place].current = version
        }
        recipes = Self.sorted(recipes)
    }

    // MARK: Changing a recipe in place

    /// Asks for a change to a variant. One at a time per recipe; the recipe stays as it is until it's done.
    func change(_ recipe: Recipe.ID, _ variant: RecipeVariant, text: String) {
        guard changes[recipe]?.status != .running else { return }
        let change = RecipeChange(recipeID: recipe, variantID: variant.id, text: text)
        changes[recipe] = change
        tasks[change.id] = Task { [weak self] in await self?.run(change, on: variant.current) }
    }

    /// The same change again, for other people: "Mihai isn't eating".
    func retryChange(of recipe: Recipe.ID, eaters people: Set<UUID>) {
        guard let change = changes[recipe], change.status != .running,
            let variant = self.recipe(recipe)?.variants.first(where: { $0.id == change.variantID })
        else { return }
        setEaters(people, of: recipe)
        self.change(recipe, variant, text: change.text)
    }

    /// Stops waiting. If the backend was about to save, the new version shows up at the next refresh.
    func stopChange(of recipe: Recipe.ID) {
        guard let change = changes.removeValue(forKey: recipe) else { return }
        tasks.removeValue(forKey: change.id)?.cancel()
    }

    /// Brings back the recipe from before the last change, as a new version. False when that failed.
    func undoChange(of recipe: Recipe.ID) async -> Bool {
        guard let change = changes[recipe], case .updated(_, let before, _) = change.status else { return true }
        do {
            try await restore(before, in: change.variantID)
            return true
        } catch {
            return false
        }
    }

    private func run(_ change: RecipeChange, on before: RecipeVersion) async {
        let generation = resetCount
        let request = RecipeEditRequest(
            variantID: change.variantID, version: before.number, text: change.text, eaters: eaters[change.recipeID])
        var status: RecipeChange.Status
        do {
            let result = try await service.edit(request, today: Day(), language: AppLocale.language)
            // A version that was saved is shown even if the cook stopped waiting for it.
            guard generation == resetCount else { return }
            if let version = result.version { show(version, in: change.variantID) }
            status = result.version.map { .updated($0, before: before, result.highlights) }
                ?? .conflict(result.conflicts, result.eaters)
        } catch {
            if Task.isCancelled || Self.isCancellation(error) { return }
            let failure = AIFailure(error)
            status = .failed(failure)
            // It may have been saved without us hearing of it, or someone else changed the recipe.
            if failure != .offline {
                await load()
                let current = recipe(change.recipeID)?.variants.first { $0.id == change.variantID }?.current
                if let current, current.number != before.number { status = .failed(.changed) }
            }
        }
        guard generation == resetCount, changes[change.recipeID]?.id == change.id else { return }
        tasks[change.id] = nil
        changes[change.recipeID]?.status = status
        if visibleRecipe != change.recipeID, let recipe = recipe(change.recipeID), let done = changes[change.recipeID] {
            onChangeFinishedAway?(recipe, done)
        }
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
        path = []
        eaters = [:]
        changes = [:]
        visibleRecipe = nil
        servings = [:]
        visibleJob = nil
    }

    private func run(_ id: RecipeJob.ID) {
        guard let request = job(id)?.request else { return }
        tasks[id] = Task { [weak self, service] in
            let status: RecipeJob.Status
            do {
                status = .done(try await service.generate(request, today: Day(), language: AppLocale.language))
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
            eaters[saved.id] = jobs[index].request.eaters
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
