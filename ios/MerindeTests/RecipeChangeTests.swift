import XCTest
@testable import Merinde

/// Changing a saved recipe in place.
@MainActor
final class RecipeChangeTests: XCTestCase {
    private let fake = FakeRecipeService()
    private lazy var model = RecipesModel(service: fake)
    private let pie = FakeRecipeService.recipe("Pie")
    private var variant: RecipeVariant { model.recipe(pie.id)!.original! }

    private func open() async {
        fake.saved = [pie]
        await model.load()
        model.recipeAppeared(pie.id)
    }

    func testAChangeReplacesTheRecipeInPlace() async {
        await open()
        let before = variant.current
        fake.edits = [.success(FakeRecipeService.edited(variant))]
        model.setEaters([FakeHouseholdService.me], of: pie.id)
        model.change(pie.id, variant, text: "less salt")
        XCTAssertEqual(model.changes[pie.id]?.status, .running)
        await model.waitForJobs()

        XCTAssertEqual(
            fake.editRequests,
            [RecipeEditRequest(variantID: variant.id, version: 1, text: "less salt", eaters: [FakeHouseholdService.me])])
        XCTAssertEqual(variant.current.number, 2)
        XCTAssertEqual(
            model.changes[pie.id]?.status,
            .updated(variant.current, before: before, RecipeHighlights(ingredients: [0])))
        XCTAssertNil(model.changes[pie.id]?.unfinishedText, "The field is empty for the next change")
    }

    func testUndoBringsTheOldVersionBack() async {
        await open()
        let before = variant.current
        fake.edits = [.success(FakeRecipeService.edited(variant))]
        model.change(pie.id, variant, text: "less salt")
        await model.waitForJobs()

        fake.restoreError = URLError(.timedOut)
        var worked = await model.undoChange(of: pie.id)
        XCTAssertFalse(worked)
        XCTAssertNotNil(model.changes[pie.id], "Undo stays, to try again")

        fake.restoreError = nil
        worked = await model.undoChange(of: pie.id)
        XCTAssertTrue(worked)
        XCTAssertEqual(fake.restored, [before])
        XCTAssertNil(model.changes[pie.id])
    }

    func testAFailureKeepsTheRecipeAndTheText() async {
        await open()
        fake.edits = [.failure(AIFailure.unusableAnswer)]
        model.change(pie.id, variant, text: "less salt")
        await model.waitForJobs()
        XCTAssertEqual(model.changes[pie.id]?.status, .failed(.unusableAnswer))
        XCTAssertEqual(model.changes[pie.id]?.unfinishedText, "less salt")
        XCTAssertEqual(variant.current.number, 1)
    }

    /// The answer got lost after it was saved, or someone else was quicker: "hasn't changed" would be a lie.
    func testAFailureAfterTheRecipeMovedOnShowsTheNewOne() async {
        await open()
        var newer = pie
        newer.variants[0].current = FakeRecipeService.edited(variant).version!
        fake.saved = [newer]
        fake.edits = [.failure(URLError(.networkConnectionLost))]
        model.change(pie.id, variant, text: "less salt")
        await model.waitForJobs()
        XCTAssertEqual(model.changes[pie.id]?.status, .failed(.changed))
        XCTAssertEqual(variant.current.number, 2)
    }

    func testAnAllergyConflictCanBeRetriedWithoutThatPerson() async {
        await open()
        let mihai = Eater(userID: UUID(), name: "Mihai"), ana = Eater(userID: UUID(), name: "Ana")
        let conflict = AllergyConflict(person: "Mihai", allergy: "nuts", allergen: "nuts", ingredient: "nuts", foundBy: ["tag"])
        fake.edits = [
            .success(RecipeEditResult(version: nil, highlights: RecipeHighlights(), eaters: [mihai, ana], conflicts: [conflict])),
            .success(FakeRecipeService.edited(variant)),
        ]
        model.change(pie.id, variant, text: "add nuts")
        await model.waitForJobs()
        XCTAssertEqual(model.changes[pie.id]?.status, .conflict([conflict], [mihai, ana]))
        XCTAssertEqual(variant.current.number, 1)

        model.retryChange(of: pie.id, eaters: [ana.userID])
        await model.waitForJobs()
        XCTAssertEqual(fake.editRequests.last?.text, "add nuts")
        XCTAssertEqual(fake.editRequests.last?.eaters, [ana.userID])
        XCTAssertEqual(model.eaters[pie.id], [ana.userID], "The recipe is checked for the same people from now on")
        XCTAssertEqual(variant.current.number, 2)
    }

    func testStoppingForgetsTheChange() async {
        await open()
        fake.edits = [.success(FakeRecipeService.edited(variant))]
        fake.whileWaiting = { try await Task.sleep(for: .seconds(5)) }
        model.change(pie.id, variant, text: "less salt")
        model.change(pie.id, variant, text: "a second one")
        XCTAssertEqual(model.changes[pie.id]?.text, "less salt", "One at a time")
        model.stopChange(of: pie.id)
        XCTAssertNil(model.changes[pie.id])
        XCTAssertEqual(variant.current.number, 1)
    }

    func testLeavingKeepsAChangeRunningAndSaysWhenItIsDone() async {
        await open()
        var told: [String] = []
        model.onChangeFinishedAway = { recipe, _ in told.append(recipe.title) }
        fake.edits = [.success(FakeRecipeService.edited(variant))]
        model.change(pie.id, variant, text: "less salt")
        model.recipeDisappeared(pie.id)
        await model.waitForJobs()
        XCTAssertEqual(told, ["Pie"])
        XCTAssertNotNil(model.changes[pie.id], "Still there to see what changed")

        model.recipeAppeared(pie.id)
        model.recipeDisappeared(pie.id)
        XCTAssertNil(model.changes[pie.id])
    }

    func testNothingShowsAfterSigningOut() async {
        await open()
        fake.edits = [.success(FakeRecipeService.edited(variant))]
        fake.whileWaiting = { @MainActor [model] in model.reset() }
        model.change(pie.id, variant, text: "less salt")
        await model.waitForJobs()
        XCTAssertTrue(model.changes.isEmpty)
        XCTAssertTrue(model.recipes.isEmpty)
    }
}
