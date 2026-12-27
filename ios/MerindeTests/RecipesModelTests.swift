import XCTest
@testable import Merinde

@MainActor
final class RecipesModelTests: XCTestCase {
    private let fake = FakeRecipeService()
    private lazy var model = RecipesModel(service: fake)
    private let conflict = AllergyConflict(person: "Mihai", allergy: "nuts", allergen: "nuts", ingredient: "almonds", foundBy: ["tag"])

    func testLoadsNewestFirst() async {
        fake.saved = [FakeRecipeService.recipe("Old", editedAt: .distantPast), FakeRecipeService.recipe("New")]
        await model.load()
        XCTAssertEqual(model.state, .loaded)
        XCTAssertEqual(model.recipes.map(\.title), ["New", "Old"])
    }

    func testFirstLoadFailureCanBeRetriedAndLaterOnesKeepTheList() async {
        fake.loadError = URLError(.notConnectedToInternet)
        await model.load()
        XCTAssertEqual(model.state, .failed("Needs internet. Check your connection and try again."))
        fake.loadError = nil
        fake.saved = [FakeRecipeService.recipe("Pie")]
        await model.load()
        XCTAssertEqual(model.state, .loaded)
        fake.loadError = URLError(.badServerResponse)
        await model.load()
        XCTAssertEqual(model.recipes.count, 1)
        XCTAssertNotNil(model.errorMessage)
    }

    func testWritingShowsProgressThenTheSavedRecipe() async {
        let pie = FakeRecipeService.recipe("Pie")
        fake.answers = [.success(FakeRecipeService.generated(pie))]
        let id = model.write(RecipeRequest(text: "pie"))
        XCTAssertEqual(model.job(id)?.status, .writing)
        XCTAssertEqual(model.openJobs.map(\.id), [id])
        await model.waitForJobs()
        XCTAssertEqual(model.recipes, [pie])
        XCTAssertTrue(model.openJobs.isEmpty)
        XCTAssertNotNil(model.job(id), "The open screen still needs it")
        model.jobAppeared(id)
        model.jobDisappeared(id)
        XCTAssertNil(model.job(id))
    }

    func testFailureKeepsTheRequestAndCanBeRetried() async {
        fake.answers = [.failure(RecipeFailure.unusableAnswer), .success(FakeRecipeService.generated(FakeRecipeService.recipe("Pie")))]
        let request = RecipeRequest(text: "pie", servings: 6)
        let id = model.write(request)
        await model.waitForJobs()
        XCTAssertEqual(model.job(id)?.status, .failed(.unusableAnswer))
        XCTAssertEqual(model.job(id)?.request, request)
        XCTAssertEqual(model.openJobs.count, 1)
        model.retry(id)
        await model.waitForJobs()
        XCTAssertEqual(fake.requests, [request, request])
        XCTAssertEqual(model.recipes.count, 1)
    }

    func testAnAllergyConflictIsNotListedAsARecipe() async {
        fake.answers = [.success(FakeRecipeService.generated(nil, conflicts: [conflict]))]
        let id = model.write(RecipeRequest(text: "trout"))
        await model.waitForJobs()
        XCTAssertTrue(model.recipes.isEmpty)
        XCTAssertEqual(model.openJobs.map(\.id), [id], "It stays in the list until it is dealt with")
    }

    func testUncheckedAllergiesStayWithTheRecipe() async {
        let pie = FakeRecipeService.recipe("Pie")
        let kiwi = UncheckedAllergy(person: "Ioana", allergy: "kiwi")
        fake.answers = [.success(FakeRecipeService.generated(pie, unchecked: [kiwi]))]
        model.write(RecipeRequest(text: "pie"))
        await model.waitForJobs()
        XCTAssertEqual(model.unchecked[pie.id], [kiwi])
    }

    func testStoppingForgetsTheRequestAndItsLateAnswer() async {
        fake.answers = [.success(FakeRecipeService.generated(FakeRecipeService.recipe("Pie")))]
        fake.whileWaiting = { try await Task.sleep(for: .seconds(5)) }
        let id = model.write(RecipeRequest(text: "pie"))
        model.path = [.job(id)]
        await Task.yield()
        model.discard(id)
        await model.waitForJobs()
        XCTAssertTrue(model.jobs.isEmpty)
        XCTAssertTrue(model.recipes.isEmpty)
        XCTAssertTrue(model.path.isEmpty)
    }

    func testTellsOnlyWhenTheScreenIsNotShowing() async {
        fake.answers = [.success(FakeRecipeService.generated(FakeRecipeService.recipe("Pie")))]
        var told: [UUID] = []
        model.onFinishedAway = { told.append($0.id) }
        let watched = model.write(RecipeRequest(text: "pie"))
        model.jobAppeared(watched)
        await model.waitForJobs()
        XCTAssertEqual(told, [])
        model.jobDisappeared(watched)
        let away = model.write(RecipeRequest(text: "pie"))
        await model.waitForJobs()
        XCTAssertEqual(told, [away])
    }

    func testARefreshInFlightKeepsARecipeJustWritten() async {
        let pie = FakeRecipeService.recipe("Pie")
        fake.answers = [.success(FakeRecipeService.generated(pie))]
        let first = Flag()
        fake.whileWaiting = { [model] in
            if await first.raise() {
                await MainActor.run { _ = model.write(RecipeRequest(text: "pie")) }
                await model.waitForJobs()
            }
        }
        await model.load()
        XCTAssertEqual(model.recipes, [pie])
        await model.load()
        XCTAssertEqual(model.recipes, [], "Later answers are the truth: someone may have deleted it")
    }

    func testSignOutDropsEverythingIncludingLateAnswers() async {
        fake.saved = [FakeRecipeService.recipe("Pie")]
        fake.whileWaiting = { [model] in await MainActor.run { model.reset() } }
        await model.load()
        XCTAssertEqual(model.state, .loading)
        XCTAssertTrue(model.recipes.isEmpty)
    }

    func testDeleteRemovesTheRecipeOnlyWhenTheBackendDid() async {
        let pie = FakeRecipeService.recipe("Pie")
        fake.saved = [pie]
        await model.load()
        fake.deleteError = URLError(.timedOut)
        await model.delete(pie)
        XCTAssertEqual(model.recipes, [pie])
        XCTAssertNotNil(model.errorMessage)
        fake.deleteError = nil
        await model.delete(pie)
        XCTAssertEqual(model.recipes, [])
        XCTAssertEqual(fake.deleted, [pie.id])
    }

    func testSearchFindsTitlesAndIngredientsWithoutDiacritics() async {
        fake.saved = [FakeRecipeService.recipe("Plăcintă")]
        await model.load()
        XCTAssertEqual(model.search("placinta").count, 1)
        XCTAssertEqual(model.search("branza spanac").count, 1)
        XCTAssertEqual(model.search("pui").count, 0)
        XCTAssertEqual(model.search("  ").count, 1)
    }
}

private actor Flag {
    private var raised = false
    /// True the first time only.
    func raise() -> Bool { defer { raised = true }; return !raised }
}
