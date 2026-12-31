import XCTest
@testable import Merinde

final class FakeCalorieGoalService: CalorieGoalService, @unchecked Sendable {
    var saved: CalorieGoal?
    var error: Error?
    /// Runs while a call is "waiting on the network", before it answers.
    var whileWaiting: (@Sendable () async -> Void)?
    /// What was sent, nil for a deletion.
    private(set) var sent: [CalorieGoal?] = []

    func goal() async throws -> CalorieGoal? {
        let answer = saved
        await whileWaiting?()
        if let error { throw error }
        return answer
    }

    func save(_ goal: CalorieGoal) async throws -> CalorieGoal {
        sent.append(goal)
        await whileWaiting?()
        if let error { throw error }
        saved = goal
        return goal
    }

    func delete() async throws {
        sent.append(nil)
        await whileWaiting?()
        if let error { throw error }
        saved = nil
    }
}

@MainActor
final class CalorieGoalTests: XCTestCase {
    private let fake = FakeCalorieGoalService()
    private lazy var model = CalorieGoalModel(service: fake)
    private let me = UUID(), mihai = UUID()

    private func goal(_ kcal: Int) -> CalorieGoal { CalorieGoal(kcal: kcal) }

    /// The same numbers as `worked_out_parts` on the server.
    func testAPartIsTheMealsShareInQuarters() {
        func part(_ meal: Meal, _ kcal: Double, _ fits: Bool = true, line: UInt = #line) -> Double? {
            let part = goal(2_000).part(of: meal, perServing: kcal)
            XCTAssertEqual(part?.fits, fits, line: line)
            return part?.size
        }
        XCTAssertEqual(part(.lunch, 560), 1.25)
        XCTAssertEqual(part(.dinner, 600), 1)
        XCTAssertEqual(part(.breakfast, 1_400, false), 0.5)
        XCTAssertEqual(part(.lunch, 200, false), 2)
        // Half a quarter goes up: 700 of 800 is 0.875.
        XCTAssertEqual(part(.lunch, 800), 1)
        XCTAssertNil(goal(2_000).part(of: .lunch, perServing: 0), "Then the portion counts")
    }

    func testSharesHaveToMakeAWholeDay() {
        var shares = CalorieGoal.Shares()
        XCTAssertTrue(shares.isWhole)
        shares[.snack] = 0
        XCTAssertFalse(shares.isWhole)
        shares[.dinner] = 40
        XCTAssertTrue(shares.isWhole)
        shares[.lunch] = 300
        XCTAssertEqual(shares[.lunch], 100)
    }

    func testNobodyKnowsWhetherThereIsAGoalUntilItIsRead() async {
        fake.error = URLError(.notConnectedToInternet)
        await model.load()
        XCTAssertFalse(model.isKnown)
        XCTAssertNotNil(model.errorMessage)
        fake.error = nil
        await model.load()
        XCTAssertTrue(model.isKnown)
        XCTAssertNil(model.goal)
        XCTAssertNil(model.errorMessage)
    }

    func testAGoalIsSentWithWhatTheyAgreedToAndThePlanIsReadAgain() async {
        var reads = 0
        model.onChanged = { reads += 1 }
        let isSaved = await model.save(goal(2_000))
        XCTAssertTrue(isSaved)
        XCTAssertEqual(fake.sent.map { $0?.consentVersion }, [CalorieGoal.consentVersion])
        XCTAssertEqual(model.goal?.kcal, 2_000)
        XCTAssertEqual(reads, 1)
    }

    func testAGoalThatIsTooLowIsntKept() async {
        fake.saved = goal(2_000)
        await model.load()
        fake.error = APIError.refused(.goalTooLow)
        let isSaved = await model.save(goal(1_100))
        XCTAssertFalse(isSaved)
        XCTAssertEqual(model.goal?.kcal, 2_000)
        XCTAssertEqual(model.errorMessage, CalorieGoalModel.tooLow)
    }

    /// A save that comes after the deletion would bring it back.
    func testADeletionWaitsForWhatIsBeingSaved() async {
        let gate = Gate()
        fake.whileWaiting = { await gate.wait() }
        let first = Task { await model.save(goal(2_000)) }
        await until { self.fake.sent.count == 1 }
        // Tasks, so that one which waits too makes the test fail and not hang.
        let second = Task { await model.save(goal(2_050)) }
        await until { self.model.goal?.kcal == 2_050 }
        let last = Task { await model.delete() }
        for _ in 0..<100 { await Task.yield() }
        XCTAssertEqual(fake.sent.count, 1)
        gate.open()
        _ = await (first.value, second.value, last.value)
        XCTAssertNil(fake.saved)
        XCTAssertNil(model.goal)
        XCTAssertEqual(fake.sent.map { $0?.kcal }, [2_000, nil], "Only the latest")
    }

    /// Leaving the number field saves what was typed there, also when the page goes away because the goal is deleted.
    func testNothingIsSavedOnceTheGoalIsToGo() async {
        fake.saved = goal(2_000)
        await model.load()
        let gate = Gate()
        fake.whileWaiting = { await gate.wait() }
        let deletion = Task { await model.delete() }
        await until { self.fake.sent.count == 1 }
        let late = Task { await model.save(goal(1_900)) }
        for _ in 0..<100 { await Task.yield() }
        XCTAssertEqual(model.goal?.kcal, 2_000)
        gate.open()
        let isDeleted = await deletion.value, isSaved = await late.value
        XCTAssertTrue(isDeleted)
        XCTAssertFalse(isSaved)
        XCTAssertNil(fake.saved)
        XCTAssertNil(model.goal)
        XCTAssertEqual(fake.sent.map { $0?.kcal }, [nil])
    }

    /// Also while the deletion still waits for an earlier save, which may fail.
    func testNothingIsSavedWhileADeletionWaits() async {
        let gate = Gate()
        fake.whileWaiting = { await gate.wait() }
        fake.error = APIError.later(nil)
        let first = Task { await model.save(goal(2_000)) }
        await until { self.fake.sent.count == 1 }
        let deletion = Task { await model.delete() }
        await until { self.model.isDeleting }
        let late = Task { await model.save(goal(1_900)) }
        for _ in 0..<100 { await Task.yield() }
        XCTAssertTrue(model.isDeleting)
        gate.open()
        _ = await (first.value, deletion.value, late.value)
        XCTAssertEqual(fake.sent.map { $0?.kcal }, [2_000, nil], "It goes also when the save before it fails")
        XCTAssertFalse(model.isDeleting)
    }

    /// Saves 2,050, and does the work while the plan is read again.
    private func whileThePlanIsRead(_ work: () async -> Void) async {
        let gate = Gate(), reads = Counter()
        model.onChanged = { if reads.next() == 1 { await gate.wait() } }
        let first = Task { await model.save(goal(2_050)) }
        await until { reads.count == 1 }
        XCTAssertFalse(model.isSaving)
        await work()
        gate.open()
        let isSaved = await first.value
        XCTAssertTrue(isSaved)
        XCTAssertEqual(reads.count, 2, "The parts are others again")
    }

    func testATapWhileThePlanIsReadIsSentToo() async {
        await whileThePlanIsRead {
            // A task, so that one which waits too makes the test fail and not hang.
            let second = Task { await model.save(goal(2_100)) }
            await until { self.fake.sent.count == 2 }
            XCTAssertEqual(fake.sent.map { $0?.kcal }, [2_050, 2_100])
            guard fake.sent.count == 2 else { return }
            let isSaved = await second.value
            XCTAssertTrue(isSaved)
        }
        XCTAssertEqual(fake.saved?.kcal, 2_100)
        XCTAssertEqual(model.goal?.kcal, 2_100)
    }

    func testADeletionWhileThePlanIsReadIsSentToo() async {
        await whileThePlanIsRead {
            let deletion = Task { await model.delete() }
            await until { self.fake.sent.count == 2 }
            XCTAssertEqual(fake.sent.map { $0?.kcal }, [2_050, nil])
            guard fake.sent.count == 2 else { return }
            let isDeleted = await deletion.value
            XCTAssertTrue(isDeleted)
        }
        XCTAssertNil(fake.saved)
        XCTAssertNil(model.goal)
        XCTAssertFalse(model.isDeleting)
    }

    func testADeletionThatFailsWhileThePlanIsReadSaysSo() async {
        let gate = Gate(), reads = Counter()
        model.onChanged = { if reads.next() == 1 { await gate.wait() } }
        let first = Task { await model.save(goal(2_050)) }
        await until { reads.count == 1 }
        fake.error = APIError.later(nil)
        let deletion = Task { await model.delete() }
        await until { self.model.errorMessage != nil }
        gate.open()
        _ = await first.value
        let isDeleted = await deletion.value
        XCTAssertFalse(isDeleted)
        XCTAssertEqual(model.goal?.kcal, 2_050)
        XCTAssertNotNil(model.errorMessage)
    }

    /// Nobody knows then whether it is gone, so nothing may say it is.
    func testADeletionIsntDoneWhenTheySignOutMeanwhile() async {
        let gate = Gate()
        fake.whileWaiting = { await gate.wait() }
        let first = Task { await model.save(goal(2_000)) }
        await until { self.fake.sent.count == 1 }
        let deletion = Task { await model.delete() }
        await until { self.model.isDeleting }
        model.reset()
        gate.open()
        _ = await first.value
        let isDeleted = await deletion.value
        XCTAssertFalse(isDeleted)
        XCTAssertEqual(fake.sent.map { $0?.kcal }, [2_000])
    }

    func testThePlanIsReadWhenOnlyTheFirstChangeWasSaved() async {
        let gate = Gate(), reads = Counter()
        model.onChanged = { _ = reads.next() }
        fake.whileWaiting = { await gate.wait() }
        let first = Task { await model.save(goal(2_000)) }
        await until { self.fake.sent.count == 1 }
        let second = Task { await model.save(goal(2_050)) }
        await until { self.model.goal?.kcal == 2_050 }
        fake.whileWaiting = { @MainActor [fake] in fake.error = APIError.later(nil) }
        gate.open()
        _ = await (first.value, second.value)
        XCTAssertEqual(model.goal?.kcal, 2_000)
        XCTAssertEqual(reads.count, 1)
    }

    func testAnAnswerDoesntReplaceWhatIsBeingTyped() {
        var field = CalorieField()
        field.show(goal(2_000))
        XCTAssertEqual(field.typed, 2_000.formatted())
        field.typed = "18"
        field.show(goal(2_050), isTyping: true)
        XCTAssertEqual(field.typed, "18")
        field.show(goal(2_050))
        XCTAssertEqual(field.typed, 2_050.formatted())
    }

    func testWhatIsTypedIsSavedOnlyWhenItCanBe() {
        var field = CalorieField()
        func commit(_ typed: String, isDeleting: Bool = false) -> Int? {
            field.typed = typed
            return field.commit(goal(2_000), isDeleting: isDeleting)?.kcal
        }
        XCTAssertEqual(commit("1.900"), 1_900)
        XCTAssertNil(commit("1900", isDeleting: true))
        XCTAssertEqual(field.typed, 2_000.formatted(), "As stored, in case it stays")
        XCTAssertNil(commit("1100"))
        XCTAssertEqual(field.problem, CalorieGoalModel.tooLow)
        XCTAssertNil(commit("4501"))
        XCTAssertNotNil(field.problem)
        XCTAssertNil(commit(""))
        XCTAssertNil(field.problem)
        XCTAssertNil(commit("2000"), "Nothing new")
        XCTAssertEqual([true, false].map { field.step(goal(1_730), up: $0)?.kcal }, [1_750, 1_700])
        XCTAssertNil(field.step(goal(4_500), up: true))
    }

    func testAGoalThatCouldntBeDeletedStays() async {
        fake.saved = goal(2_000)
        await model.load()
        fake.error = APIError.later(nil)
        fake.whileWaiting = { @MainActor [model] in XCTAssertEqual(model.goal?.kcal, 2_000, "Gone only once it is") }
        let isDeleted = await model.delete()
        XCTAssertFalse(isDeleted)
        XCTAssertEqual(model.goal?.kcal, 2_000)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isDeleting)
        (fake.error, fake.whileWaiting) = (nil, nil)
        let isSaved = await model.save(goal(1_900))
        XCTAssertTrue(isSaved, "It can be changed again")
    }

    func testAnAnswerAfterSigningOutDoesntShow() async {
        fake.saved = goal(2_000)
        fake.whileWaiting = { @MainActor [model] in model.reset() }
        await model.load()
        XCTAssertNil(model.goal)
        XCTAssertFalse(model.isKnown)
        _ = await model.save(goal(1_900))
        XCTAssertNil(model.goal)
        XCTAssertFalse(model.isSaving)
    }

    func testARefreshDoesntUndoAChange() async {
        fake.saved = goal(2_000)
        let gate = Gate(), calls = Counter()
        // Only the load is slow: its answer is from before the change, and comes after it.
        fake.whileWaiting = { if calls.next() == 1 { await gate.wait() } }
        let load = Task { await model.load() }
        await until { calls.count == 1 }
        _ = await model.save(goal(1_900))
        gate.open()
        await load.value
        XCTAssertEqual(model.goal?.kcal, 1_900)
    }

    // MARK: The day

    private func nutrition(_ kcal: Double) -> RecipeNutrition {
        RecipeNutrition(perServing: .init(kcal: kcal, protein: 10), isEstimated: true, lines: [])
    }

    func testTheDayCountsOnlyTheirOwnParts() async throws {
        let plans = FakePlanService(), plan = PlanModel(service: plans), day = Day(), soup = UUID(), pie = UUID(), hers = UUID()
        plan.members = { [me, mihai] in [me, mihai] }
        func dish(_ meal: Meal, _ variant: UUID, _ parts: [(UUID, Double)], people: Set<UUID>? = nil) -> PlannedMeal {
            PlannedMeal(
                id: UUID(), place: MealPlace(day: day, meal: meal), dish: people == nil ? 0 : 1, forPeople: people, variantID: variant, servings: nil,
                toCook: 4, parts: parts.map { EaterPart(person: $0.0, size: $0.1) })
        }
        plans.saved = [
            dish(.breakfast, UUID(), [(me, 1)]), dish(.lunch, soup, [(me, 1.25), (mihai, 1)]), dish(.dinner, pie, [(mihai, 2)]),
            dish(.dinner, hers, [(me, 0.5)], people: [me]),
        ]
        await plan.load()
        let numbers = [soup: nutrition(400), pie: nutrition(1_000), hers: nutrition(600)]
        func total(_ person: UUID) -> DayNutrition? { plan.nutrition(of: person, on: day) { $0.variantID.flatMap { numbers[$0] } } }
        XCTAssertEqual(total(me)?.values.kcal, 800)
        XCTAssertEqual(total(me)?.without, [.breakfast])
        XCTAssertNil(total(UUID()))
        XCTAssertEqual(PortionText.day(800, of: goal(2_000)), "~800 of \(2_000.formatted()) kcal")
        let lunch = try XCTUnwrap(plan.meals.first { $0.variantID == soup })
        XCTAssertEqual(OwnPart(lunch, of: me, nutrition(400))?.shown, "Your part: 1¼ · ~500\u{a0}kcal")
        XCTAssertEqual(OwnPart(lunch, of: me, nil)?.shown, "Your part: 1¼")
        XCTAssertNil(OwnPart(lunch, of: UUID(), nutrition(400)))
    }
}
