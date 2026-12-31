import XCTest
@testable import Merinde

@MainActor
final class RecipesModelTests: XCTestCase {
    private let fake = FakeRecipeService()
    private lazy var model = RecipesModel(service: fake)

    func testLoadsNewestFirst() async {
        fake.saved = [FakeRecipeService.recipe("Old", editedAt: .distantPast), FakeRecipeService.recipe("New")]
        await model.load()
        XCTAssertEqual(model.state, .loaded)
        XCTAssertEqual(model.recipes.map(\.title), ["New", "Old"])
    }

    func testAnOlderAnswerDoesntReplaceANewerOne() async {
        fake.saved = [FakeRecipeService.recipe("Old")]
        fake.whileWaiting = { @MainActor [fake, model] in
            fake.whileWaiting = nil
            fake.saved = [FakeRecipeService.recipe("New")]
            await model.load()
        }
        await model.load()
        XCTAssertEqual(model.recipes.map(\.title), ["New"])
    }

    func testAnOlderAnswerDoesntSayThatTheWarningsAreUpToDate() async {
        fake.saved = [FakeRecipeService.recipe("Pie")]
        await model.load()
        fake.whileWaiting = { @MainActor [fake, model] in
            fake.whileWaiting = nil
            fake.loadError = URLError(.timedOut)
            await model.load()
            fake.loadError = nil
        }
        await model.load()
        XCTAssertTrue(model.mayBeOutdated)
        await model.load()
        XCTAssertFalse(model.mayBeOutdated)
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
        XCTAssertTrue(model.mayBeOutdated, "Nothing says that the warnings on them are still right")
        fake.loadError = nil
        await model.load()
        XCTAssertFalse(model.mayBeOutdated)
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
        XCTAssertEqual(fake.calls[0], fake.calls[1], "So a recipe whose answer got lost isn't written twice")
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
        XCTAssertEqual(model.content(of: variant).servings, 6, "The list's pill counts for the same number")
        XCTAssertEqual(model.servings(of: try XCTUnwrap(soup.original)), 4)
        model.reset()
        XCTAssertEqual(model.servings(of: variant), 4)
    }

    func testARestoreWhoseAnswerGotLostIsDone() async throws {
        let pie = FakeRecipeService.recipe("Pie")
        fake.saved = [pie]
        await model.load()
        let variant = try XCTUnwrap(pie.original), current = variant.current
        let old = RecipeVersion(id: UUID(), number: 0, content: FakeRecipeService.content(servings: 2), createdBy: nil, createdAt: .distantPast)
        let restored = RecipeVersion(id: UUID(), number: 2, content: old.content, createdBy: nil, createdAt: Date())
        for error in [URLError(.networkConnectionLost), APIError.refused(.changed)] as [Error] {
            // Lost now, or with the try before this one.
            fake.restoreError = error
            fake.history = [restored, current, old]
            let answer = try await model.restore(old, in: variant.id, over: current)
            XCTAssertEqual(answer, restored)
            XCTAssertEqual(model.recipe(pie.id)?.original?.current, restored)
        }
        // Version 2 is someone else's change.
        fake.history = [RecipeVersion(id: UUID(), number: 2, content: current.content, createdBy: nil, createdAt: Date()), current, old]
        do {
            try await model.restore(old, in: variant.id, over: current)
            XCTFail("Expected an error")
        } catch { XCTAssertEqual(error as? AIFailure, .changed) }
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
        fake.answers = [.success(FakeRecipeService.generated(nil, checks: [FakeRecipeService.nuts(UUID())]))]
        let id = model.write(RecipeRequest(text: "trout"))
        await model.waitForJobs()
        XCTAssertTrue(model.recipes.isEmpty)
        XCTAssertEqual(model.openJobs.map(\.id), [id], "It stays in the list until it is dealt with")
    }

    func testChecksDontCountOnceSomeonesAllergiesChanged() async {
        fake.saved = [FakeRecipeService.recipe("Pie")]
        await model.load()
        // The change arrives while an answer is on its way, which was made before it.
        let model = model, loads = Counter()
        fake.whileWaiting = {
            guard loads.next() == 1 else { return }
            await model.allergiesChanged()
        }
        await model.load()
        XCTAssertEqual(loads.count, 2, "Read again")
        XCTAssertFalse(model.mayBeOutdated)
        fake.whileWaiting = nil
        fake.loadError = URLError(.notConnectedToInternet)
        model.allergiesChanged()
        XCTAssertTrue(model.mayBeOutdated)
        await model.load()
        XCTAssertTrue(model.mayBeOutdated)
    }

    /// The server gives an old answer again, with the checks from back then.
    func testARecipeThatCouldntBeReadAgainCountsAsCheckedForNothing() async {
        let someone = UUID()
        model.allergies = { [someone: ["nuts"]] }
        await model.load()
        XCTAssertEqual(model.checkedFor, [someone: ["nuts"]])
        fake.answers = [.success(FakeRecipeService.generated(FakeRecipeService.recipe("Pie")))]
        fake.loadError = URLError(.timedOut)
        model.write(RecipeRequest(text: "pie"))
        await model.waitForJobs()
        XCTAssertEqual(model.recipes.map(\.title), ["Pie"])
        XCTAssertEqual(model.checkedFor, [:])
        model.reset()
        XCTAssertNil(model.checkedFor)
    }

    func testNotEatingEndsWithTheDayAndLeavesNobodyElseOut() {
        let ana = UUID(), mihai = UUID(), ioana = UUID(), pie = UUID()
        let today = Day("2026-10-30")!, tomorrow = Day("2026-10-31")!
        var home: Set = [ana, mihai]
        model.members = { home }
        model.leaveOut(mihai, of: pie, today: today)
        XCTAssertEqual(model.eaters(of: pie, today: today), [ana])
        home.insert(ioana)
        XCTAssertEqual(model.eaters(of: pie, today: today), [ana, ioana], "Joined since, and nobody said they aren't eating")
        XCTAssertNil(model.eaters(of: pie, today: tomorrow), "Everyone again")
    }

    func testSomeoneWhoJustJoinedCountsBeforeThePhoneKnowsThem() async {
        let ana = UUID(), mihai = UUID(), ioana = UUID()
        var pie = FakeRecipeService.recipe("Pie")
        pie.variants[0].current.checks = [FakeRecipeService.nuts(mihai), FakeRecipeService.nuts(ioana)]
        let home = HouseholdInfo(id: UUID(), name: "P", members: [
            HouseholdMember(userID: ana, displayName: "Ana", role: .owner), HouseholdMember(userID: mihai, displayName: "Mihai", role: .member),
        ], currentUserID: ana)
        model.members = { [ana, mihai] }
        fake.saved = [pie]
        await model.load()
        model.leaveOut(mihai, of: pie.id)
        XCTAssertEqual(model.check(pie.original, of: pie.id, in: home).warnings.map(\.id), [ioana])
        // Opened from a meal that was planned without Mihai before Ioana joined.
        XCTAssertEqual(model.check(pie.original, of: pie.id, meal: [mihai], in: home).warnings.map(\.id), [ioana])
        XCTAssertEqual(model.eaters(of: pie.id, meal: [mihai]), [ana, ioana])
    }

    func testWhoAMealLeavesOutIsOnlyLeftOutWhereItIsOpen() async {
        let ana = UUID(), mihai = UUID(), ioana = UUID()
        var pie = FakeRecipeService.recipe("Pie")
        pie.variants[0].current.checks = [FakeRecipeService.nuts(mihai), FakeRecipeService.nuts(ioana)]
        fake.saved = [pie]
        await model.load()
        model.members = { [ana, mihai, ioana] }
        let fakePlan = FakePlanService(), plan = PlanModel(service: fakePlan)
        plan.members = { [ana, mihai, ioana] }
        let meal = PlannedMeal(id: UUID(), place: MealPlace(day: Day(), meal: .dinner), variantID: pie.variants[0].id, servings: 2, leftOut: [mihai])
        fakePlan.saved = [meal]
        await plan.load()
        guard case .planned(pie.id, let open) = plan.route(to: pie.id, pie.variants[0], for: meal) else { return XCTFail("The screen has to know") }
        let leavesOut = plan.leavesOut(open)
        func warned(_ meal: Set<UUID>?) -> [UUID] { model.check(pie.original, of: pie.id, meal: meal, in: nil).warnings.map(\.id) }
        XCTAssertEqual(warned(leavesOut), [ioana])
        XCTAssertEqual(Set(warned(nil)), [mihai, ioana], "The list")
        XCTAssertEqual(model.leftOut(of: pie.id), [], "Add to plan")
        // A change asked for there is for the same people.
        fake.edits = [.success(FakeRecipeService.edited(pie.variants[0]))]
        model.change(pie.id, pie.variants[0], text: "less salt", meal: leavesOut)
        await model.waitForJobs()
        XCTAssertEqual(fake.editRequests.last?.eaters, [ana, ioana])
        // Ana isn't eating something else today; this meal is for her too.
        model.leaveOut(ana, of: pie.id)
        XCTAssertEqual(model.eaters(of: pie.id, meal: leavesOut), [ana, ioana])
        XCTAssertEqual(model.leftOut(of: pie.id), [ana], "By hand")
    }

    func testServingsOfAMealStayWithIt() async {
        let pie = FakeRecipeService.recipe("Pie"), variant = pie.variants[0], written = variant.current.content.servings
        fake.saved = [pie]
        await model.load()
        var meal = OpenMeal(planned: written + 3, of: variant)
        XCTAssertEqual(model.servings(of: variant, meal: meal), written + 3)
        XCTAssertEqual(model.content(of: variant, meal: meal).servings, written + 3)
        XCTAssertEqual(model.servings(of: variant), written, "The list and Add to plan")
        // As written, though the recipe elsewhere is for another number.
        model.setServings(written + 1, of: variant)
        meal.setServings(written, of: variant)
        XCTAssertEqual(model.servings(of: variant, meal: meal), written)
        XCTAssertEqual(model.servings(of: variant), written + 1)
        // "Make it for 9" is about this number too. What the plan is for isn't.
        meal.setServings(written + 2, of: variant)
        var bigger = variant
        bigger.current = RecipeVersion(id: UUID(), number: 2, content: FakeRecipeService.content(servings: 9), createdBy: nil, createdAt: Date())
        XCTAssertEqual(meal.servings(of: bigger), written + 3)
        XCTAssertNil(OpenMeal(planned: nil, of: variant).servings(of: bigger))
    }

    /// Mihai is left out by hand, and Ana by the meal. Undo in Add to plan is about Mihai.
    func testUndoCountsThoseLeftOutByHandInTheOpenMealToo() async {
        let ana = UUID(), mihai = UUID(), pie = FakeRecipeService.recipe("Pie"), fakePlan = FakePlanService(), plan = PlanModel(service: fakePlan)
        let planned = PlannedMeal(id: UUID(), place: MealPlace(day: Day(), meal: .dinner), variantID: pie.variants[0].id, servings: 2, leftOut: [ana])
        fakePlan.saved = [planned]
        await plan.load()
        var meal = OpenMeal(planned: nil, of: pie.variants[0], id: planned.id, place: planned.place)
        model.leaveOut(mihai, of: pie.id)
        meal.leaveOut(mihai)
        meal.count(model.leftOut(of: pie.id))
        XCTAssertEqual(plan.leavesOut(meal), [ana])
        meal.countEveryone()
        XCTAssertEqual(plan.leavesOut(meal), [])
    }

    func testEveryoneLeftOutIsNamedWithOrWithoutAllergies() {
        let ana = UUID(), mihai = UUID()
        let home = HouseholdInfo(id: UUID(), name: "P", members: [
            HouseholdMember(userID: ana, displayName: "Ana", role: .owner), HouseholdMember(userID: mihai, displayName: "Mihai", role: .member),
        ], currentUserID: ana)
        let pie = FakeRecipeService.recipe("Pie")
        model.members = { [ana, mihai] }
        XCTAssertEqual(model.check(pie.original, of: pie.id, in: home).notEating(in: home), [])
        model.leaveOut(mihai, of: pie.id)
        XCTAssertEqual(model.check(pie.original, of: pie.id, in: home).notEating(in: home).map(\.name), ["Mihai"])
        model.countEveryone(in: pie.id)
        XCTAssertEqual(model.leftOut(of: pie.id), [])
    }

    /// Ana was the only one eating. She leaves, and Dan joins.
    func testNobodyStaysLeftOutWhenTheOnlyEaterLeaves() {
        let ana = UUID(), mihai = UUID(), dan = UUID(), pie = UUID()
        model.members = { [ana, mihai] }
        model.leaveOut(mihai, of: pie)
        XCTAssertEqual(model.eaters(of: pie), [ana])
        model.members = { [mihai, dan] }
        model.membersLeft([ana])
        model.membersJoined([dan])
        XCTAssertNil(model.eaters(of: pie), "Everyone")
    }

    /// Mihai isn't eating. Then Ana leaves, before the recipe is there or after it failed.
    func testANewRecipeCountsEveryoneWhenSomeoneLeavesMeanwhile() async throws {
        let ana = UUID(), mihai = UUID(), dan = UUID(), pie = FakeRecipeService.recipe("Pie")
        let written = GeneratedRecipe(title: pie.title, cover: 1, content: pie.variants[0].current.content, saved: pie, eaters: [], checks: [])
        for fails in [false, true] {
            fake.whileWaiting = nil
            model.membersJoined([ana])
            model.members = { [ana, mihai, dan] }
            let leave: @MainActor @Sendable () -> Void = { [model] in
                model.members = { [mihai, dan] }
                model.membersLeft([ana])
            }
            fake.answers = fails ? [.failure(URLError(.badServerResponse)), .success(written)] : [.success(written)]
            if !fails { fake.whileWaiting = { await leave() } }
            let job = model.write(RecipeRequest(text: "Pie", away: [mihai]))
            await model.waitForJobs()
            if fails {
                XCTAssertEqual(fake.requests.last?.eaters, [ana, dan])
                leave()
                model.retry(job)
                await model.waitForJobs()
                XCTAssertEqual(fake.requests.last?.eaters ?? [mihai, dan], [mihai, dan])
            }
            XCTAssertEqual(model.recipe(pie.id)?.id, pie.id)
            XCTAssertEqual(model.leftOut(of: pie.id), [])
        }
    }

    func testWhoComesBackCountsAndIsKnownAgain() async {
        let ana = UUID(), mihai = UUID(), dan = UUID()
        var pie = FakeRecipeService.recipe("Pie")
        pie.variants[0].current.checks = [FakeRecipeService.nuts(mihai)]
        fake.saved = [pie]
        await model.load()
        model.members = { [ana, dan] }
        model.leaveOut(mihai, of: pie.id)
        model.membersLeft([mihai])
        XCTAssertEqual(model.knownPeople, [ana, dan])
        model.membersJoined([mihai])
        XCTAssertTrue(model.gone.isEmpty)
        XCTAssertEqual(model.knownPeople, [ana, dan, mihai], "Their checks name them before the household does")
        XCTAssertEqual(model.leftOut(of: pie.id), [], "Nobody left them out since")
        XCTAssertEqual(model.leftOut(of: pie.id, meal: [mihai]), [mihai], "By name, after they came back")
    }

    func testWhatIsSentCountsWhoJustJoinedToo() async throws {
        let ana = UUID(), mihai = UUID(), joined = UUID()
        var pie = FakeRecipeService.recipe("Pie")
        pie.variants[0].current.checks = [FakeRecipeService.nuts(mihai), FakeRecipeService.nuts(joined)]
        fake.saved = [pie]
        await model.load()
        model.members = { [ana, mihai] }
        // Add to plan sends the same people.
        model.leaveOut(mihai, of: pie.id)
        XCTAssertEqual(model.eaters(of: pie.id), [ana, joined])
        fake.edits = [.success(FakeRecipeService.edited(pie.variants[0]))]
        model.change(pie.id, pie.variants[0], text: "add nuts")
        await model.waitForJobs()
        XCTAssertEqual(fake.editRequests.last?.eaters, [ana, joined])
    }

    func testWhoIsLeftOutByNameStaysOut() async {
        let ana = UUID(), mihai = UUID(), joined = UUID()
        var pie = FakeRecipeService.recipe("Pie")
        pie.variants[0].current.checks = [FakeRecipeService.nuts(mihai), FakeRecipeService.nuts(joined)]
        fake.saved = [pie]
        await model.load()
        model.members = { [ana, mihai] }
        model.leaveOut(joined, of: pie.id)
        XCTAssertEqual(model.eaters(of: pie.id), [ana, mihai])
        model.leaveOut(mihai, of: pie.id)
        XCTAssertEqual(model.eaters(of: pie.id), [ana])
        XCTAssertTrue(model.check(pie.variants[0], of: pie.id, in: nil).warnings.isEmpty)
    }

    func testARecipeWrittenForSomeIsCheckedForThem() async {
        let ana = UUID(), mihai = UUID()
        let household = HouseholdInfo(id: UUID(), name: "P", members: [
            HouseholdMember(userID: ana, displayName: "Ana", role: .owner), HouseholdMember(userID: mihai, displayName: "Mihai", role: .member),
        ], currentUserID: ana)
        func eating(_ recipe: Recipe) -> [String] { model.check(recipe.original, of: recipe.id, in: household).eating.map(\.name) }
        model.members = { [ana, mihai] }
        let pie = FakeRecipeService.recipe("Pie"), soup = FakeRecipeService.recipe("Soup")
        fake.answers = [.success(FakeRecipeService.generated(pie)), .success(FakeRecipeService.generated(soup))]
        model.write(RecipeRequest(text: "pie", away: [mihai]))
        await model.waitForJobs()
        model.write(RecipeRequest(text: "soup"))
        await model.waitForJobs()
        XCTAssertEqual(fake.requests[0].eaters, [ana])
        XCTAssertEqual(eating(pie), ["Ana"])
        XCTAssertEqual(eating(soup), ["Ana", "Mihai"])
        model.countEveryone(in: pie.id)
        XCTAssertEqual(eating(pie), ["Ana", "Mihai"])
        model.leaveOut(mihai, of: pie.id)
        model.reset()
        XCTAssertEqual(eating(pie), ["Ana", "Mihai"])
    }

    func testAnotherRequestIsAnotherCall() async {
        fake.answers = [.failure(AIFailure.interrupted), .success(FakeRecipeService.generated(FakeRecipeService.recipe("Pie")))]
        let id = model.write(RecipeRequest(text: "pie"))
        await model.waitForJobs()
        model.retry(id, with: RecipeRequest(text: "small pie"))
        await model.waitForJobs()
        XCTAssertNotEqual(fake.calls[0], fake.calls[1], "The server refuses other words under the same id")
        await until { !self.fake.stopped.isEmpty }
        XCTAssertEqual(fake.stopped, [fake.calls[0]], "The first may still be running")
    }

    func testStoppingTellsTheServerAndShowsWhatWasSavedAlready() async {
        fake.whileWaiting = { try await Task.sleep(for: .seconds(5)) }
        fake.answers = [.failure(AIFailure.unavailable)]
        let id = model.write(RecipeRequest(text: "pie"))
        await until { !self.fake.calls.isEmpty }
        fake.whileWaiting = nil
        fake.saved = [FakeRecipeService.recipe("Pie")]
        fake.stopWorks = false
        model.discard(id)
        await until { !self.model.recipes.isEmpty }
        XCTAssertEqual(fake.stopped, fake.calls)
        XCTAssertEqual(model.recipes.map(\.title), ["Pie"])
    }

    /// Holds the answer back until the person is gone, whatever happens to the task that waits for it.
    private func answerLate(after leave: (RecipeJob.ID) -> Void) async {
        fake.answers = [.success(FakeRecipeService.generated(FakeRecipeService.recipe("Pie")))]
        let gate = Gate(), told = Counter()
        fake.whileWaiting = { await gate.wait() }
        model.onFinishedAway = { _ in _ = told.next() }
        let id = model.write(RecipeRequest(text: "pie"))
        await until { !self.fake.calls.isEmpty }
        leave(id)
        fake.whileWaiting = nil
        gate.open()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(model.jobs.isEmpty)
        XCTAssertTrue(model.recipes.isEmpty)
        XCTAssertEqual(told.count, 0)
    }

    func testAnAnswerAfterSigningOutIsDropped() async { await answerLate { _ in model.reset() } }
    func testAnAnswerAfterStoppingIsDropped() async {
        await answerLate {
            model.path = [.job($0)]
            model.discard($0)
        }
        XCTAssertTrue(model.path.isEmpty)
    }

    /// The server gives its answer to the same request again for a day, with the checks from back then.
    func testARecipeWrittenEarlierKeepsTheChecksOfNow() async {
        let old = FakeRecipeService.recipe("Pie"), nuts = [FakeRecipeService.nuts(UUID())]
        var now = old
        let version = old.variants[0].current
        now.variants[0].current = RecipeVersion(
            id: version.id, number: version.number, content: version.content, createdBy: nil, createdAt: version.createdAt, checks: nuts)
        fake.answers = [.failure(AIFailure.interrupted), .success(FakeRecipeService.generated(old))]
        let id = model.write(RecipeRequest(text: "pie"))
        await model.waitForJobs()
        fake.saved = [now]
        model.retry(id)
        await model.waitForJobs()
        XCTAssertEqual(model.recipes, [now])
        XCTAssertFalse(model.mayBeOutdated)
    }

    func testARecipeThatCantBeCheckedAgainShowsWithCaution() async {
        for isLoaded in [true, false] {
            model.reset()
            fake.loadError = nil
            if isLoaded { await model.load() }
            fake.loadError = URLError(.timedOut)
            fake.answers = [.success(FakeRecipeService.generated(FakeRecipeService.recipe("Pie")))]
            model.write(RecipeRequest(text: "pie"))
            await model.waitForJobs()
            XCTAssertEqual(model.recipes.count, 1)
            XCTAssertTrue(model.mayBeOutdated, "\(isLoaded)")
        }
    }

    /// The list never loaded, but one was written.
    func testANewAllergyCountsForAListThatNeverLoaded() async {
        fake.saved = [FakeRecipeService.recipe("Pie")]
        await model.load()
        XCTAssertFalse(model.mayBeOutdated)
        model.reset()
        model.allergiesChanged()
        XCTAssertFalse(model.mayBeOutdated, "Nothing to warn about")
        fake.loadError = URLError(.timedOut)
        fake.answers = [.success(FakeRecipeService.generated(FakeRecipeService.recipe("Pie")))]
        model.write(RecipeRequest(text: "pie"))
        await model.waitForJobs()
        XCTAssertNotEqual(model.state, .loaded)
        model.allergiesChanged()
        XCTAssertTrue(model.mayBeOutdated)
    }

    func testWhoLeftTheHouseholdDoesntEat() {
        let ana = UUID(), gone = UUID(), pie = UUID()
        model.members = { [ana, gone] }
        model.leaveOut(ana, of: pie)
        XCTAssertEqual(model.eaters(of: pie), [gone])
        model.members = { [ana] }
        XCTAssertNil(model.eaters(of: pie), "Everyone")
    }

    /// The server refuses someone who has left, and an older check still names them.
    func testWhoLeftIsNotTakenForSomeoneWhoJustJoined() async {
        let ana = UUID(), mihai = UUID(), gone = UUID()
        var pie = FakeRecipeService.recipe("Pie")
        pie.variants[0].current.checks = [FakeRecipeService.nuts(gone)]
        fake.saved = [pie]
        await model.load()
        model.members = { [ana, mihai] }
        model.leaveOut(mihai, of: pie.id)
        XCTAssertEqual(model.eaters(of: pie.id), [ana, gone])
        model.membersLeft([gone])
        XCTAssertEqual(model.knownPeople, [ana, mihai])
        XCTAssertNil(model.eaters(of: pie.id), "Everyone, until Mihai is left out again")
        model.leaveOut(mihai, of: pie.id)
        XCTAssertEqual(model.eaters(of: pie.id), [ana])
    }

    // MARK: Someone joins while a new recipe is written

    private let ana = UUID(), mihai = UUID(), ioana = UUID()

    private func refused(_ people: [UUID], for eaters: [UUID]) -> Result<GeneratedRecipe, Error> {
        .success(GeneratedRecipe(
            title: "Trout", cover: 2, content: FakeRecipeService.content, saved: nil, eaters: eaters, checks: people.map(FakeRecipeService.nuts)))
    }

    func testWhoJoinsWhileANewRecipeIsWrittenCounts() async {
        var home: Set = [ana, mihai]
        model.members = { home }
        let pie = FakeRecipeService.recipe("Pie")
        fake.answers = [.success(FakeRecipeService.generated(pie))]
        model.write(RecipeRequest(text: "pie", away: [mihai]))
        home.insert(ioana)
        await model.waitForJobs()
        XCTAssertEqual(fake.requests.last?.eaters, [ana])
        XCTAssertEqual(model.eaters(of: pie.id), [ana, ioana])
    }

    func testWhoJoinsBeforeANewRecipeIsAskedAgainCounts() async {
        var home: Set = [ana, mihai]
        model.members = { home }
        fake.answers = [refused([mihai], for: [ana, mihai])]
        let id = model.write(RecipeRequest(text: "trout"))
        await model.waitForJobs()
        home.insert(ioana)
        var request = model.job(id)!.request
        request.away.insert(mihai)
        model.retry(id, with: request)
        await model.waitForJobs()
        XCTAssertEqual(fake.requests.last?.eaters, [ana, ioana])
        XCTAssertNotEqual(fake.calls[0], fake.calls[1])
    }

    /// Only the refusal named her: this phone hasn't read the household since.
    func testTryAgainKeepsWhoOnlyTheRefusalNamedInANewRecipe() async {
        model.members = { [ana, mihai] in [ana, mihai] }
        fake.answers = [refused([mihai], for: [ana, mihai, ioana]), .failure(AIFailure.unavailable), .failure(AIFailure.unavailable)]
        let id = model.write(RecipeRequest(text: "trout"))
        await model.waitForJobs()
        var request = model.job(id)!.request
        request.away.insert(mihai)
        model.retry(id, with: request)
        await model.waitForJobs()
        XCTAssertEqual(model.job(id)?.status, .failed(.unavailable))
        model.retry(id)
        await model.waitForJobs()
        XCTAssertEqual(fake.requests.map(\.eaters), [nil, [ana, ioana], [ana, ioana]])
        XCTAssertEqual(fake.calls[1], fake.calls[2], "The same request")
    }

    func testTryAgainAlsoWritesForWhoJoinedSince() async {
        var home: Set = [ana, mihai]
        model.members = { home }
        fake.answers = [.failure(AIFailure.interrupted)]
        let id = model.write(RecipeRequest(text: "pie", away: [mihai]))
        await model.waitForJobs()
        home.insert(ioana)
        model.retry(id)
        await model.waitForJobs()
        XCTAssertEqual(fake.requests.last?.eaters, [ana, ioana])
        XCTAssertNotEqual(fake.calls[0], fake.calls[1], "Other people are another request")
    }

    // MARK: A new recipe that isn't in the list

    func testAnUnsavedRecipeSaysThatItsCheckIsOld() async {
        var allergies = [ana: [], mihai: ["nuts"]]
        model.allergies = { allergies }
        fake.answers = [refused([mihai], for: [ana, mihai])]
        let id = model.write(RecipeRequest(text: "trout"))
        await model.waitForJobs()
        XCTAssertFalse(model.isOutdated(model.job(id)!))
        allergies[ioana] = ["milk"]
        XCTAssertFalse(model.isOutdated(model.job(id)!), "It isn't for her")
        allergies[ana] = ["fish"]
        XCTAssertTrue(model.isOutdated(model.job(id)!))
        await model.load()
        XCTAssertTrue(model.isOutdated(model.job(id)!), "Reading the saved ones doesn't check it")
        model.retry(id, with: RecipeRequest(text: "trout without almonds"))
        await model.waitForJobs()
        XCTAssertFalse(model.isOutdated(model.job(id)!))
    }

    func testANewRecipeNobodyCanReadShowsInTheList() async {
        let pie = FakeRecipeService.recipe("Pie")
        fake.saved = [pie]
        fake.answers = [.failure(AIFailure.unusableAnswer)]
        let id = model.write(RecipeRequest(text: "pie"))
        await model.waitForJobs()
        XCTAssertEqual(model.job(id)?.status, .failed(.unusableAnswer))
        XCTAssertEqual(model.recipes, [pie])
    }

    func testAFailedListNeverCoversARecipe() async {
        fake.loadError = URLError(.notConnectedToInternet)
        await model.load()
        XCTAssertNotNil(model.fullScreenFailure)
        XCTAssertNil(model.rowFailure)
        fake.answers = [.success(FakeRecipeService.generated(FakeRecipeService.recipe("Pie")))]
        let id = model.write(RecipeRequest(text: "pie"))
        XCTAssertNil(model.fullScreenFailure)
        XCTAssertNotNil(model.rowFailure, "The others didn't disappear, they couldn't be loaded")
        await model.waitForJobs()
        model.jobDisappeared(id)
        XCTAssertEqual(model.recipes.count, 1)
        XCTAssertNil(model.fullScreenFailure)
        XCTAssertNotNil(model.rowFailure)
    }

    func testTellsOnlyWhenTheScreenIsNotShowing() async {
        fake.answers = [.success(FakeRecipeService.generated(FakeRecipeService.recipe("Pie")))]
        var told: [UUID] = []
        model.onFinishedAway = { told.append($0.id) }
        var here: [UUID] = []
        model.onFinishedHere = { here.append($0.id) }
        let watched = model.write(RecipeRequest(text: "pie"))
        model.jobAppeared(watched)
        await model.waitForJobs()
        XCTAssertEqual(told, [])
        XCTAssertEqual(here, [watched], "VoiceOver says it")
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
