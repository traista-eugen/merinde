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
        XCTAssertEqual(fake.restored.map(\.0), [before.id])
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

    /// The answer got lost after it was saved. The same call again gives that answer, and doesn't change it once more.
    func testALostAnswerIsAskedForAgainWithTheSameCall() async {
        await open()
        let before = variant.current, answer = FakeRecipeService.edited(variant)
        var newer = pie
        newer.variants[0].current = answer.version!
        fake.saved = [newer]
        fake.edits = [.failure(AIFailure.interrupted), .success(answer)]
        model.change(pie.id, variant, text: "less salt")
        await model.waitForJobs()
        XCTAssertEqual(model.changes[pie.id]?.status, .failed(.interrupted), "Whose version 2 it is, nobody knows yet")
        XCTAssertEqual(variant.current.number, 2)

        model.change(pie.id, variant, text: "less salt")
        await model.waitForJobs()
        XCTAssertEqual(fake.editRequests.map(\.version), [1, 1])
        XCTAssertEqual(fake.calls[0], fake.calls[1])
        XCTAssertEqual(variant.current.number, 2, "Not changed twice")
        XCTAssertEqual(
            model.changes[pie.id]?.status, .updated(answer.version!, before: before, RecipeHighlights(ingredients: [0])), "And it can be undone")
    }

    func testAfterSomeoneElsesChangeItIsAskedOfTheirVersion() async {
        await open()
        var newer = pie
        newer.variants[0].current = FakeRecipeService.edited(variant).version!
        fake.saved = [newer]
        fake.edits = [.failure(APIError.refused(.changed)), .success(FakeRecipeService.edited(newer.variants[0]))]
        model.change(pie.id, variant, text: "less salt")
        await model.waitForJobs()
        XCTAssertEqual(model.changes[pie.id]?.status, .failed(.changed))
        XCTAssertEqual(variant.current.number, 2)
        model.change(pie.id, variant, text: "less salt")
        await model.waitForJobs()
        XCTAssertEqual(fake.editRequests.map(\.version), [1, 2])
        XCTAssertNotEqual(fake.calls[0], fake.calls[1])
    }

    func testAnOldAnswerDoesntHideANewerVersion() async {
        await open()
        let answer = FakeRecipeService.edited(variant)
        var newest = pie
        newest.variants[0].current = FakeRecipeService.edited(RecipeVariant(id: variant.id, name: "", current: answer.version!)).version!
        fake.saved = [newest]
        fake.edits = [.failure(AIFailure.interrupted), .success(answer)]
        model.change(pie.id, variant, text: "less salt")
        await model.waitForJobs()
        model.change(pie.id, variant, text: "less salt")
        await model.waitForJobs()
        XCTAssertEqual(variant.current.number, 3)
    }

    func testAnAllergyConflictCanBeRetriedWithoutThatPerson() async {
        await open()
        let mihai = UUID(), ana = UUID(), nuts = FakeRecipeService.nuts(mihai)
        fake.edits = [
            .success(RecipeEditResult(version: nil, highlights: RecipeHighlights(), eaters: [mihai, ana], checks: [nuts])),
            .success(FakeRecipeService.edited(variant)),
        ]
        model.change(pie.id, variant, text: "add nuts")
        await model.waitForJobs()
        XCTAssertEqual(model.changes[pie.id]?.status, .conflict([nuts], eaters: [mihai, ana]))
        XCTAssertEqual(variant.current.number, 1)

        model.retryChange(of: pie.id, eaters: [ana])
        await model.waitForJobs()
        XCTAssertEqual(fake.editRequests.last?.text, "add nuts")
        XCTAssertEqual(fake.editRequests.last?.eaters, [ana])
        XCTAssertEqual(model.eaters(of: pie.id), [ana], "The recipe is checked for the same people from now on")
        XCTAssertEqual(variant.current.number, 2)
    }

    func testStoppingForgetsTheChange() async {
        await open()
        fake.edits = [.success(FakeRecipeService.edited(variant))]
        fake.whileWaiting = { try await Task.sleep(for: .seconds(5)) }
        model.change(pie.id, variant, text: "less salt")
        model.change(pie.id, variant, text: "a second one")
        await until { !self.fake.calls.isEmpty }
        XCTAssertEqual(model.changes[pie.id]?.text, "less salt", "One at a time")
        model.stopChange(of: pie.id)
        XCTAssertNil(model.changes[pie.id])
        XCTAssertEqual(variant.current.number, 1)
        await until { !self.fake.stopped.isEmpty }
        XCTAssertEqual(fake.stopped, fake.calls)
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

    // MARK: Variants

    func testANewVariantShowsNextToTheOriginal() async {
        await open()
        let original = variant
        let noEggs = FakeRecipeService.variant("No eggs")
        fake.newVariants = [.success(NewVariantResult(variant: noEggs, eaters: [], checks: []))]
        model.change(pie.id, original, text: "no eggs", kind: .variant)
        await model.waitForJobs()

        XCTAssertEqual(fake.variantRequests.map(\.text), ["no eggs"])
        XCTAssertTrue(fake.editRequests.isEmpty)
        XCTAssertEqual(model.recipe(pie.id)?.variants, [original, noEggs])
        XCTAssertEqual(model.changes[pie.id]?.status, .added(noEggs))
        XCTAssertEqual(model.selectedVariant(of: model.recipe(pie.id)!), noEggs, "It switches to the new one")

        model.select(original.id, of: pie.id)
        XCTAssertEqual(model.selectedVariant(of: model.recipe(pie.id)!), original)
    }

    /// Someone else's variant used to be shown as one's own, and "Try again" made a second one.
    func testAVariantWhoseAnswerGotLostIsNotMadeTwice() async {
        await open()
        let original = variant, noEggs = FakeRecipeService.variant("No eggs"), theirs = FakeRecipeService.variant("Theirs")
        var withBoth = pie
        withBoth.variants += [noEggs, theirs]
        fake.newVariants = [
            .failure(AIFailure.interrupted), .success(NewVariantResult(variant: noEggs, eaters: [], checks: [])),
        ]
        fake.whileWaiting = { [fake, withBoth] in fake.saved = [withBoth] }
        model.change(pie.id, original, text: "no eggs", kind: .variant)
        await model.waitForJobs()
        XCTAssertEqual(model.changes[pie.id]?.status, .failed(.interrupted))
        model.change(pie.id, original, text: "no eggs", kind: .variant)
        await model.waitForJobs()
        XCTAssertEqual(fake.calls[0], fake.calls[1])
        XCTAssertEqual(model.changes[pie.id]?.status, .added(noEggs))
        XCTAssertEqual(model.recipe(pie.id)?.variants, [original, noEggs, theirs])
    }

    func testAVariantThatBreaksAnAllergyIsAskedAgainAsAVariant() async {
        await open()
        fake.newVariants = [
            .success(NewVariantResult(variant: nil, eaters: [], checks: [FakeRecipeService.nuts(UUID())])),
            .success(NewVariantResult(variant: FakeRecipeService.variant("Nuts"), eaters: [], checks: [])),
        ]
        model.change(pie.id, variant, text: "with nuts", kind: .variant)
        await model.waitForJobs()
        XCTAssertEqual(model.recipe(pie.id)?.variants.count, 1)
        model.retryChange(of: pie.id, eaters: [UUID()])
        await model.waitForJobs()
        XCTAssertEqual(fake.variantRequests.count, 2)
        XCTAssertEqual(model.recipe(pie.id)?.variants.count, 2)
    }

    func testRenaming() async {
        await open()
        var worked = await model.rename(variant, of: pie.id, to: "  Vegan \n")
        XCTAssertTrue(worked)
        XCTAssertEqual(fake.renamed, ["Vegan"])
        XCTAssertEqual(variant.name, "Vegan")

        worked = await model.rename(variant, of: pie.id, to: "  ")
        XCTAssertTrue(worked)
        XCTAssertEqual(fake.renamed.count, 1, "An empty name changes nothing")

        fake.variantError = URLError(.timedOut)
        worked = await model.rename(variant, of: pie.id, to: "Other")
        XCTAssertFalse(worked)
        XCTAssertEqual(variant.name, "Vegan", "The old name is back")
    }

    func testDeletingAVariantKeepsAtLeastOne() async {
        let noEggs = FakeRecipeService.variant("No eggs")
        var both = pie
        both.variants.append(noEggs)
        fake.saved = [both]
        await model.load()
        model.select(noEggs.id, of: pie.id)

        fake.variantError = URLError(.timedOut)
        var worked = await model.delete(noEggs, of: pie.id)
        XCTAssertFalse(worked)
        XCTAssertEqual(model.recipe(pie.id)?.variants.count, 2)

        fake.variantError = nil
        worked = await model.delete(noEggs, of: pie.id)
        XCTAssertTrue(worked)
        XCTAssertEqual(model.selectedVariant(of: model.recipe(pie.id)!), pie.variants[0])

        worked = await model.delete(pie.variants[0], of: pie.id)
        XCTAssertFalse(worked)
        XCTAssertEqual(fake.deletedVariants, [noEggs.id])
    }

    // MARK: Favourites

    func testMarkingAVariant() async {
        let noEggs = FakeRecipeService.variant("No eggs")
        var both = pie
        both.variants.append(noEggs)
        fake.saved = [both]
        await model.load()

        var worked = await model.setFavourite(true, noEggs.id, of: pie.id)
        XCTAssertTrue(worked)
        let recipe = model.recipe(pie.id)!
        XCTAssertEqual(recipe.variants.map(\.isFavourite), [false, true])
        XCTAssertEqual(model.selectedVariant(of: recipe)?.id, noEggs.id, "A favourite opens first")

        fake.variantError = URLError(.timedOut)
        worked = await model.setFavourite(false, noEggs.id, of: pie.id)
        XCTAssertFalse(worked)
        XCTAssertEqual(model.recipe(pie.id)?.isFavourite, true, "The heart is back")
    }

    func testTheListMarksTheVariantThatOpensAndUnmarksThemAll() async {
        var noEggs = FakeRecipeService.variant("No eggs")
        var both = pie
        both.variants.append(noEggs)
        fake.saved = [both]
        await model.load()
        var worked = await model.toggleFavourite(model.recipe(pie.id)!)
        XCTAssertTrue(worked)
        XCTAssertEqual(fake.favourites, [pie.variants[0].id: true])

        noEggs.isFavourite = true
        both.variants = [model.recipe(pie.id)!.variants[0], noEggs]
        fake.saved = [both]
        await model.load()
        worked = await model.toggleFavourite(model.recipe(pie.id)!)
        XCTAssertTrue(worked)
        XCTAssertEqual(fake.favourites, [pie.variants[0].id: false, noEggs.id: false])
        XCTAssertEqual(model.recipe(pie.id)?.isFavourite, false)
    }
}
