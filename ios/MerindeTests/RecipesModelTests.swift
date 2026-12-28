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
        fake.answers = [.failure(AIFailure.unusableAnswer), .success(FakeRecipeService.generated(FakeRecipeService.recipe("Pie")))]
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

    func testRestoringAVersionMakesItCurrentAsANewVersion() async throws {
        let old = FakeRecipeService.recipe("Old", editedAt: .distantPast), new = FakeRecipeService.recipe("New")
        fake.saved = [old, new]
        await model.load()
        let variant = try XCTUnwrap(old.original)
        let current = try XCTUnwrap(model.recipe(old.id)?.original?.current)
        let restored = try await model.restore(variant.current, in: variant.id, over: current)
        XCTAssertEqual(fake.restored.map(\.over), [current.id])
        XCTAssertEqual(model.recipe(old.id)?.original?.current, restored)
        XCTAssertEqual(restored.number, 3)
        XCTAssertEqual(model.recipe(new.id), new, "Other recipes stay as they were")
        XCTAssertEqual(model.recipes.map(\.title), ["Old", "New"], "The one just changed goes first")
    }

    func testServingsAreKeptPerVariantUntilSigningOut() async throws {
        let pie = FakeRecipeService.recipe("Pie"), soup = FakeRecipeService.recipe("Soup")
        let variant = try XCTUnwrap(pie.original)
        XCTAssertEqual(model.servings(of: variant), 4)
        model.setServings(6, of: variant)
        XCTAssertEqual(model.servings(of: variant), 6)
        XCTAssertEqual(model.servings(of: try XCTUnwrap(soup.original)), 4)
        model.reset()
        XCTAssertEqual(model.servings(of: variant), 4)
    }

    func testAFailedRestoreChangesNothing() async throws {
        let pie = FakeRecipeService.recipe("Pie")
        fake.saved = [pie]
        await model.load()
        fake.restoreError = URLError(.notConnectedToInternet)
        let variant = try XCTUnwrap(pie.original)
        do {
            try await model.restore(variant.current, in: variant.id, over: variant.current)
            XCTFail("Expected an error")
        } catch {}
        XCTAssertEqual(model.recipes, [pie])
    }

    func testALoadThatStartedBeforeADeleteDoesNotBringTheRecipeBack() async {
        let pie = FakeRecipeService.recipe("Pie"), fake = fake, model = model
        fake.saved = [pie]
        await model.load()
        fake.whileWaiting = {
            fake.whileWaiting = nil
            await model.delete(pie)
            fake.saved = []
        }
        await model.load()
        XCTAssertTrue(model.recipes.isEmpty)
    }

    func testAnAllergyConflictIsNotListedAsARecipe() async {
        fake.answers = [.success(FakeRecipeService.generated(nil, conflicts: [conflict]))]
        let id = model.write(RecipeRequest(text: "trout"))
        await model.waitForJobs()
        XCTAssertTrue(model.recipes.isEmpty)
        XCTAssertEqual(model.openJobs.map(\.id), [id], "It stays in the list until it is dealt with")
    }

    func testARecipeWrittenForSomeIsCheckedForThem() async {
        let ana = AllergyCheck.Person(id: UUID(), name: "Ana", allergies: [])
        let mihai = AllergyCheck.Person(id: UUID(), name: "Mihai", allergies: ["nuts"])
        let pie = FakeRecipeService.recipe("Pie"), soup = FakeRecipeService.recipe("Soup")
        fake.answers = [.success(FakeRecipeService.generated(pie)), .success(FakeRecipeService.generated(soup))]
        model.write(RecipeRequest(text: "pie", eaters: [ana.id]))
        await model.waitForJobs()
        model.write(RecipeRequest(text: "soup"))
        await model.waitForJobs()
        XCTAssertEqual(model.eating(pie.id, of: [ana, mihai]), [ana])
        XCTAssertEqual(model.eating(soup.id, of: [ana, mihai]), [ana, mihai])
        model.setEaters(nil, of: pie.id)
        XCTAssertEqual(model.eating(pie.id, of: [ana, mihai]), [ana, mihai])
        model.setEaters([ana.id], of: pie.id)
        model.reset()
        XCTAssertEqual(model.eating(pie.id, of: [ana, mihai]), [ana, mihai])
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
