import XCTest
@testable import Merinde

/// How long a recipe takes, and adding that to one from before steps had times.
@MainActor
final class StepTimesTests: XCTestCase {
    private let fake = FakeRecipeService()
    private lazy var model = RecipesModel(service: fake)
    private let pie = FakeRecipeService.recipe("Pie")
    private var variant: RecipeVariant { model.recipe(pie.id)!.original! }
    private let times = RecipeTimes(totalMinutes: 80, handsOnMinutes: 0, steps: [.init(minutes: 80, handsOff: true, during: nil)])

    private func open() async {
        fake.saved = [pie]
        await model.load()
        model.recipeAppeared(pie.id)
    }

    private func timed(_ version: RecipeVersion) -> RecipeVersion {
        var version = version
        version.times = times
        return version
    }

    func testTheTimesGoIntoTheVersionOnScreen() async {
        await open()
        let before = variant.current
        XCTAssertNil(model.stepTimesRequest(of: variant))
        fake.timed = [.success(timed(before))]
        fake.whileWaiting = { [model, pie] in
            await MainActor.run {
                guard let variant = model.recipe(pie.id)?.original, variant.current.times == nil else { return }
                XCTAssertNotNil(model.stepTimesRequest(of: variant))
                XCTAssertNil(model.stepTimesRequest(of: variant)?.failure, "Running")
            }
        }
        let news = await model.addStepTimes(to: variant)
        XCTAssertEqual(news, String(localized: "The steps have times now"))
        XCTAssertEqual(fake.timesAskedFor, [1])
        XCTAssertEqual(variant.current, timed(before), "The same version, with times")
        XCTAssertEqual(variant.current.totalMinutes, 80)
        XCTAssertNil(model.stepTimesRequest(of: variant))
        await model.addStepTimes(to: variant)
        XCTAssertEqual(fake.timesAskedFor, [1], "They are there")
    }

    /// The answer has the checks from when it was made; the recipes were read since.
    func testTheChecksThatAreThereStay() async {
        await open()
        let old = timed(variant.current)
        var safer = pie
        safer.variants[0].current.checks = [FakeRecipeService.nuts(UUID())]
        fake.saved = [safer]
        fake.timed = [.success(old)]
        await model.addStepTimes(to: variant)
        XCTAssertEqual(variant.current.checks, safer.variants[0].current.checks)
        XCTAssertEqual(variant.current.times, times)
    }

    /// The answer is the version from before then, which must not come back.
    func testSomeoneChangesTheRecipeMeanwhile() async {
        await open()
        let old = variant
        var newer = pie
        newer.variants[0].current = RecipeVersion(
            id: UUID(), number: 2, content: FakeRecipeService.content(servings: 2), createdBy: nil, createdAt: Date())
        fake.saved = [newer]
        fake.timed = [.success(timed(old.current))]
        let news = await model.addStepTimes(to: old)
        XCTAssertNil(news)
        XCTAssertEqual(variant.current, newer.variants[0].current)
        XCTAssertNil(model.stepTimesRequest(of: variant), "It can be asked for again, for the new one")

        // The same when the server says so instead.
        await open()
        fake.saved = [newer]
        fake.timed = [.failure(APIError.refused(.changed)), .success(timed(newer.variants[0].current))]
        await model.addStepTimes(to: variant)
        XCTAssertEqual(variant.current.number, 2)
        XCTAssertNil(model.stepTimesRequest(of: variant))
        await model.addStepTimes(to: variant)
        XCTAssertEqual(fake.timesAskedFor, [1, 1, 2])
        XCTAssertEqual(variant.current.times, times)
        XCTAssertEqual(Set(fake.calls.map(\.id)).count, 3, "Another version is another call")
    }

    func testAFailureSaysWhyAndTheSameCallIsTriedAgain() async {
        await open()
        fake.timed = [.failure(URLError(.timedOut)), .success(timed(variant.current))]
        let news = await model.addStepTimes(to: variant)
        XCTAssertEqual(news, AIFailure.interrupted.explanationOfTimes)
        XCTAssertEqual(model.stepTimesRequest(of: variant)?.failure, .interrupted)
        XCTAssertNil(variant.current.times)
        let first = fake.calls
        await model.addStepTimes(to: variant)
        XCTAssertEqual(variant.current.times, times)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(fake.calls, first + first, "Paid for once")
    }

    /// They were saved, and only the answer got lost.
    func testALostAnswerIsFoundInTheList() async {
        await open()
        var there = pie
        there.variants[0].current.times = times
        fake.saved = [there]
        fake.timed = [.failure(URLError(.timedOut))]
        let news = await model.addStepTimes(to: variant)
        XCTAssertEqual(news, String(localized: "The steps have times now"))
        XCTAssertEqual(variant.current.times, times)
    }

    func testAnAnswerAfterSigningOutIsDropped() async {
        await open()
        fake.timed = [.success(timed(variant.current))]
        fake.whileWaiting = { [model] in await model.reset() }
        let news = await model.addStepTimes(to: variant)
        XCTAssertNil(news)
        XCTAssertEqual(model.recipes, [])
    }

    func testServingsDontChangeTheTimes() async {
        await open()
        model.setServings(8, of: variant)
        fake.timed = [.success(timed(variant.current))]
        await model.addStepTimes(to: variant)
        XCTAssertEqual(variant.current.times, times)
        XCTAssertEqual(model.content(of: variant).servings, 8)
    }

    // MARK: Words

    func testTheWords() {
        let times = RecipeTimes(totalMinutes: 100, handsOnMinutes: 25, steps: [])
        XCTAssertEqual(StepTimesText.total(times), "1 h 40 min in total · 25 min of work")
        func step(_ minutes: Int, _ handsOff: Bool, _ during: Int?) -> String {
            StepTimesText.step(RecipeTimes.Step(minutes: minutes, handsOff: handsOff, during: during))
        }
        XCTAssertEqual(step(10, false, nil), "10 min")
        XCTAssertEqual(step(80, true, nil), "1 h 20 min · runs on its own")
        XCTAssertEqual(step(15, false, 2), "15 min · during step 2")
        XCTAssertEqual(step(20, true, 2), "20 min · runs on its own · during step 2")
        XCTAssertEqual(StepTimesText.total(times, Amount.spokenMinutes), "1 hour, 40 minutes in total · 25 minutes of work")
    }

    func testMoreServingsMayTakeLonger() {
        XCTAssertNil(StepTimesText.servings(written: 4, shown: 4))
        XCTAssertEqual(StepTimesText.servings(written: 4, shown: 8), "The times are for 4 servings. 8 may take longer.")
        XCTAssertEqual(StepTimesText.servings(written: 4, shown: 2), "The times are for 4 servings.")
        XCTAssertEqual(StepTimesText.servings(written: 1, shown: 2), "The times are for 1 serving. 2 may take longer.")
    }
}
