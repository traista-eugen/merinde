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
        model.members = { [FakeHouseholdService.me, self.other] }
    }

    private let other = UUID()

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
        var failure = await model.undoChange(of: pie.id)
        XCTAssertEqual(failure, .interrupted)
        XCTAssertNotNil(model.changes[pie.id], "Undo stays, to try again")

        fake.restoreError = nil
        failure = await model.undoChange(of: pie.id)
        XCTAssertNil(failure)
        XCTAssertEqual(fake.restored.map(\.0), [before.id])
        XCTAssertNil(model.changes[pie.id])
    }

    func testUndoDoesntHideWhatSomeoneElseDid() async {
        await open()
        fake.edits = [.success(FakeRecipeService.edited(variant))]
        model.change(pie.id, variant, text: "less salt")
        await model.waitForJobs()
        var newer = pie
        newer.variants[0].current = RecipeVersion(
            id: UUID(), number: 3, content: FakeRecipeService.content(servings: 2), createdBy: nil, createdAt: Date())
        fake.saved = [newer]
        fake.restoreError = APIError.refused(.changed)
        let failure = await model.undoChange(of: pie.id)
        XCTAssertEqual(failure, .changed)
        XCTAssertEqual(variant.current, newer.variants[0].current, "Their version shows")
    }

    func testAnotherNumberOfServingsReplacesTheSteppers() async {
        await open()
        let bigger = RecipeVersion(id: UUID(), number: 2, content: FakeRecipeService.content(servings: 8), createdBy: nil, createdAt: Date())
        fake.edits = [
            .success(RecipeEditResult(version: bigger, highlights: RecipeHighlights(), eaters: [], checks: [])),
        ]
        model.setServings(6, of: variant)
        model.change(pie.id, variant, text: "make it for 8")
        await model.waitForJobs()
        XCTAssertEqual(model.servings(of: variant), 8)
        // Any other change leaves the number alone.
        model.setServings(6, of: variant)
        let salty = RecipeVersion(id: UUID(), number: 3, content: bigger.content, createdBy: nil, createdAt: Date())
        fake.edits = [.success(RecipeEditResult(version: salty, highlights: RecipeHighlights(), eaters: [], checks: []))]
        model.change(pie.id, variant, text: "more salt")
        await model.waitForJobs()
        XCTAssertEqual(model.servings(of: variant), 6)
    }

    func testTheOutcomeShowsOnlyOnItsVariant() async {
        let noEggs = FakeRecipeService.variant("No eggs")
        var both = pie
        both.variants.append(noEggs)
        fake.saved = [both]
        await model.load()
        fake.edits = [.success(FakeRecipeService.edited(variant))]
        model.change(pie.id, variant, text: "less salt")
        XCTAssertNotNil(model.change(on: pie.id, noEggs.id), "One at a time, so the bar says what is running")
        await model.waitForJobs()
        XCTAssertNotNil(model.change(on: pie.id, variant.id))
        XCTAssertNil(model.change(on: pie.id, noEggs.id))
    }

    func testOnlyTheTextOfTheFinishedChangeLeavesTheField() async {
        await open()
        fake.newVariants = [.success(NewVariantResult(variant: FakeRecipeService.variant("No nuts"), eaters: [], checks: []))]
        model.change(pie.id, variant, text: "without almonds", kind: .variant)
        XCTAssertEqual(model.changes[pie.id]?.textLeft(of: ""), "without almonds")
        XCTAssertEqual(model.changes[pie.id]?.textLeft(of: "less salt"), "less salt")
        await model.waitForJobs()
        XCTAssertEqual(model.changes[pie.id]?.textLeft(of: "less salt"), "less salt", "It was never sent")
        XCTAssertEqual(model.changes[pie.id]?.textLeft(of: " without almonds "), "")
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

    /// The server gives its answer to the same request again for a day, with the checks from back then.
    private func checked(_ version: RecipeVersion, _ checks: [MemberCheck]) -> RecipeVersion {
        RecipeVersion(
            id: version.id, number: version.number, content: version.content, createdBy: nil, createdAt: version.createdAt, checks: checks)
    }

    func testAnAnswerGivenAgainDoesntTakeAWarningAway() async {
        await open()
        let answer = FakeRecipeService.edited(variant), nuts = [FakeRecipeService.nuts(UUID())]
        var newer = pie
        newer.variants[0].current = checked(answer.version!, nuts)
        fake.saved = [newer]
        fake.edits = [.failure(AIFailure.interrupted), .success(answer)]
        for fails in [false, true] {
            model.change(pie.id, variant, text: "less salt")
            await model.waitForJobs()
            XCTAssertEqual(variant.current.checks, nuts)
            // The second time the recipes can't be read, so the answer is all there is.
            fake.loadError = fails ? nil : URLError(.timedOut)
        }
        XCTAssertTrue(model.mayBeOutdated)
    }

    func testAnAnswerIsShownWithTheChecksOfNow() async {
        await open()
        let answer = FakeRecipeService.edited(variant), nuts = [FakeRecipeService.nuts(UUID())]
        var newer = pie
        newer.variants[0].current = checked(answer.version!, nuts)
        fake.saved = [newer]
        fake.edits = [.success(answer)]
        model.change(pie.id, variant, text: "less salt")
        await model.waitForJobs()
        XCTAssertEqual(variant.current.checks, nuts)
        XCTAssertFalse(model.mayBeOutdated)
        // The same for a variant.
        let noEggs = FakeRecipeService.variant("No eggs")
        var now = noEggs
        now.current = checked(noEggs.current, nuts)
        newer.variants.append(now)
        fake.saved = [newer]
        fake.newVariants = [.success(NewVariantResult(variant: noEggs, eaters: [], checks: []))]
        model.change(pie.id, variant, text: "no eggs", kind: .variant)
        await model.waitForJobs()
        XCTAssertEqual(model.recipe(pie.id)?.variants.last?.current.checks, nuts)
    }

    func testAnAnswerThatCantBeCheckedAgainShowsWithCaution() async {
        for kind in [RecipeChange.Kind.update, .variant] {
            fake.loadError = nil
            await open()
            XCTAssertFalse(model.mayBeOutdated)
            fake.edits = [.success(FakeRecipeService.edited(variant))]
            fake.newVariants = [.success(NewVariantResult(variant: FakeRecipeService.variant("No eggs"), eaters: [], checks: []))]
            fake.loadError = URLError(.timedOut)
            model.change(pie.id, variant, text: "no eggs", kind: kind)
            await model.waitForJobs()
            XCTAssertTrue(kind == .update ? variant.current.number == 2 : model.recipe(pie.id)?.variants.count == 2)
            XCTAssertTrue(model.mayBeOutdated)
        }
    }

    /// It may have been saved, so nothing says that the recipe is as it was.
    func testAnAnswerNobodyCanReadLoadsTheRecipe() async {
        await open()
        var newer = pie
        newer.variants[0].current = FakeRecipeService.edited(variant).version!
        fake.saved = [newer]
        fake.edits = [.failure(APIError.unreadable)]
        model.change(pie.id, variant, text: "less salt")
        await model.waitForJobs()
        XCTAssertEqual(model.changes[pie.id]?.status, .failed(.unusableAnswer))
        XCTAssertEqual(variant.current.number, 2)
        for kind in [RecipeChange.Kind.update, .variant] {
            XCTAssertNotEqual(AIFailure.unusableAnswer.explanation(of: kind), AIFailure.unavailable.explanation(of: kind))
        }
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
        model.members = { [mihai, ana] }
        fake.edits = [
            .success(RecipeEditResult(version: nil, highlights: RecipeHighlights(), eaters: [mihai, ana], checks: [nuts])),
            .success(FakeRecipeService.edited(variant)),
        ]
        model.change(pie.id, variant, text: "add nuts")
        await model.waitForJobs()
        XCTAssertEqual(model.changes[pie.id]?.status, .conflict([nuts], eaters: [mihai, ana]))
        XCTAssertEqual(variant.current.number, 1)

        model.retryChange(of: pie.id, leavingOut: mihai)
        await model.waitForJobs()
        XCTAssertEqual(fake.editRequests.last?.text, "add nuts")
        XCTAssertEqual(fake.editRequests.last?.eaters, [ana])
        XCTAssertEqual(model.eaters(of: pie.id), [ana], "The recipe is checked for the same people from now on")
        XCTAssertEqual(variant.current.number, 2)
    }

    func testLeavingSomeoneOutKeepsWhoJustJoinedUntilTheyAreLeftOutToo() async {
        await open()
        let ana = UUID(), mihai = UUID(), joined = UUID()
        let checks = [FakeRecipeService.nuts(mihai), FakeRecipeService.nuts(joined)]
        // Only the refusal names them: the recipes here are older.
        model.members = { [ana, mihai] }
        fake.edits = [[ana, mihai, joined], [ana, joined]].map {
            .success(RecipeEditResult(version: nil, highlights: RecipeHighlights(), eaters: $0, checks: checks))
        } + [.success(FakeRecipeService.edited(variant))]
        model.change(pie.id, variant, text: "add nuts")
        await model.waitForJobs()
        model.retryChange(of: pie.id, leavingOut: mihai)
        await model.waitForJobs()
        XCTAssertEqual(fake.editRequests.last?.eaters, [ana, joined])
        model.retryChange(of: pie.id, leavingOut: joined)
        await model.waitForJobs()
        XCTAssertEqual(fake.editRequests.last?.eaters, [ana])
    }

    func testWhoJoinsBetweenTheRefusalAndTheTapCounts() async {
        await open()
        let ana = UUID(), mihai = UUID(), ioana = UUID()
        var home: Set = [ana, mihai]
        model.members = { home }
        fake.edits = [
            .success(RecipeEditResult(
                version: nil, highlights: RecipeHighlights(), eaters: [ana, mihai], checks: [FakeRecipeService.nuts(mihai)])),
            .success(FakeRecipeService.edited(variant)),
        ]
        model.change(pie.id, variant, text: "add nuts")
        await model.waitForJobs()
        home.insert(ioana)
        model.retryChange(of: pie.id, leavingOut: mihai)
        await model.waitForJobs()
        XCTAssertEqual(fake.editRequests.last?.eaters, [ana, ioana])
        XCTAssertEqual(model.eaters(of: pie.id), [ana, ioana], "Also in the list and in Add to plan")
    }

    /// Without allergies there is no check that names them, and this phone hasn't read the household since.
    func testTryAgainKeepsWhoOnlyTheRefusalNamed() async {
        await open()
        let ana = UUID(), mihai = UUID(), ioana = UUID()
        model.members = { [ana, mihai] }
        fake.edits = [
            .success(RecipeEditResult(
                version: nil, highlights: RecipeHighlights(), eaters: [ana, mihai, ioana], checks: [FakeRecipeService.nuts(mihai)])),
            .failure(AIFailure.unavailable),
        ]
        model.change(pie.id, variant, text: "add nuts")
        await model.waitForJobs()
        model.retryChange(of: pie.id, leavingOut: mihai)
        await model.waitForJobs()
        XCTAssertEqual(model.changes[pie.id]?.status, .failed(.unavailable))
        model.change(pie.id, variant, text: "add nuts")
        await model.waitForJobs()
        XCTAssertEqual(fake.editRequests.map(\.eaters), [nil, [ana, ioana], [ana, ioana]])
    }

    func testAVariantDeletedMeanwhileDoesntComeBack() async {
        await open()
        fake.newVariants = [.success(NewVariantResult(variant: FakeRecipeService.variant("No eggs"), eaters: [], checks: []))]
        fake.savesVariants = false
        model.change(pie.id, variant, text: "no eggs", kind: .variant)
        await model.waitForJobs()
        XCTAssertEqual(model.recipe(pie.id)?.variants.count, 1)
        XCTAssertEqual(model.changes[pie.id]?.status, .failed(.changed))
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
        model.retryChange(of: pie.id, leavingOut: UUID())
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
        var outcome = await model.delete(noEggs, of: pie.id)
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(model.recipe(pie.id)?.variants.count, 2)

        fake.variantError = nil
        outcome = await model.delete(noEggs, of: pie.id)
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(model.selectedVariant(of: model.recipe(pie.id)!), pie.variants[0])

        outcome = await model.delete(pie.variants[0], of: pie.id)
        XCTAssertEqual(outcome, .isLast)
        XCTAssertEqual(fake.deletedVariants, [noEggs.id])
    }

    func testTheLastVariantStaysWhenSomeoneElseDeletedTheOther() async {
        var both = pie
        both.variants.append(FakeRecipeService.variant("No eggs"))
        fake.saved = [both]
        await model.load()
        fake.saved = [pie]
        fake.variantError = APIError.refused(.lastVariant)
        let outcome = await model.delete(pie.variants[0], of: pie.id)
        XCTAssertEqual(outcome, .isLast)
        XCTAssertEqual(model.recipe(pie.id)?.variants, pie.variants, "The list is right again")
    }

    func testThePageStaysOnItsVariant() async {
        let noEggs = FakeRecipeService.variant("No eggs")
        var both = pie
        both.variants.append(noEggs)
        fake.saved = [both]
        await model.load()
        model.recipeAppeared(pie.id)
        both.variants[1].isFavourite = true
        fake.saved = [both]
        await model.load()
        XCTAssertEqual(model.selectedVariant(of: model.recipe(pie.id)!)?.id, pie.variants[0].id)
        model.recipeDisappeared(pie.id)
        XCTAssertEqual(model.selectedVariant(of: model.recipe(pie.id)!)?.id, noEggs.id, "The favourite opens next time")
    }

    // MARK: Favourites

    func testQuickTapsOnTheHeartEndWithTheLast() async {
        await open()
        let id = variant.id, model = model, pie = pie, taps = Counter()
        fake.whileSavingFavourite = {
            // While the first is on its way: another tap, and a refresh that still reads the old heart.
            guard taps.next() == 1 else { return }
            _ = await model.setFavourite(false, id, of: pie.id)
            await model.load()
        }
        _ = await model.setFavourite(true, id, of: pie.id)
        XCTAssertEqual(fake.favouriteCalls, [true, false])
        XCTAssertEqual(variant.isFavourite, false)
        fake.whileSavingFavourite = { await model.load() }
        _ = await model.setFavourite(true, id, of: pie.id)
        XCTAssertEqual(variant.isFavourite, true, "Not as the refresh read it")
    }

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
