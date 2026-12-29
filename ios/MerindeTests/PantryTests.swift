import XCTest
@testable import Merinde

@MainActor
final class PantryModelTests: XCTestCase {
    private let fake = FakePantryService()
    private lazy var pantry = PantryModel(service: fake, editDelay: .milliseconds(20))
    private let eggs = DraftItem(name: "Eggs", amount: .quantity(6, .pc))

    func testAddedItemsShowAtOnceAndCanBeUndone() async throws {
        await pantry.load()
        let batch = UUID()
        try await pantry.apply([.add(eggs), .add(DraftItem(name: "Rice", amount: .level(.low)))], batch: batch)
        XCTAssertEqual(pantry.items.map(\.name), ["Eggs", "Rice"])
        await pantry.undo(batch)
        XCTAssertEqual(fake.undone, [batch])
        XCTAssertTrue(pantry.items.isEmpty)
    }

    func testAnOlderAnswerDoesntReplaceANewerOne() async {
        let pantry = pantry, fake = fake
        fake.saved = [PantryItem(id: UUID(), name: "Lapte", amount: .level(.have), expiresOn: nil, isEstimated: false)]
        fake.whileWaiting = {
            fake.whileWaiting = nil
            fake.saved = []
            await pantry.load()
        }
        let isLoaded = await pantry.load()
        XCTAssertTrue(isLoaded)
        XCTAssertTrue(pantry.items.isEmpty)
    }

    func testUsingUpShowsAtOnceAndComesBackWhenItCannotBeSaved() async {
        let id = await stocked()
        let pantry = pantry, fake = fake
        fake.whileWaiting = {
            fake.whileWaiting = nil
            let amount = await pantry.item(id)?.amount
            XCTAssertEqual(amount, .quantity(0, .pc))
        }
        let taken = await pantry.take(id, .thrownAway, batch: UUID())
        XCTAssertEqual(taken, .done)
        XCTAssertEqual(fake.changes, [[.take(id, .thrownAway, nil)]])

        _ = await stocked()
        fake.changeError = URLError(.timedOut)
        let failed = await pantry.take(pantry.items[0].id, .used, batch: UUID())
        XCTAssertEqual(failed, .failed)
        XCTAssertEqual(pantry.items[0].amount, .quantity(6, .pc))
    }

    func testAFailedUndoKeepsTheItemsAndSaysSo() async throws {
        fake.saved = [PantryItem(id: UUID(), name: "Eggs", amount: .level(.have), expiresOn: nil, isEstimated: false)]
        await pantry.load()
        fake.undoError = URLError(.notConnectedToInternet)
        await pantry.undo(UUID())
        XCTAssertEqual(pantry.items.count, 1)
        XCTAssertNotNil(pantry.errorMessage)
    }

    func testALoadThatStartedBeforeAnAddDoesNotHideTheNewItem() async throws {
        let pantry = pantry, eggs = eggs, fake = fake
        fake.whileWaiting = {
            fake.whileWaiting = nil
            try await pantry.apply([.add(eggs)], batch: UUID())
        }
        await pantry.load()
        XCTAssertEqual(pantry.items.map(\.name), ["Eggs"])
    }

    func testAnAnswerAfterSigningOutIsDropped() async {
        fake.saved = [PantryItem(id: UUID(), name: "Eggs", amount: .level(.have), expiresOn: nil, isEstimated: false)]
        let pantry = pantry
        fake.whileWaiting = { await pantry.reset() }
        await pantry.load()
        XCTAssertTrue(pantry.items.isEmpty)
        XCTAssertEqual(pantry.state, .loading)
    }

    func testAFailedRefreshKeepsTheItems() async {
        fake.saved = [PantryItem(id: UUID(), name: "Eggs", amount: .level(.have), expiresOn: nil, isEstimated: false)]
        await pantry.load()
        fake.loadError = URLError(.timedOut)
        await pantry.load()
        XCTAssertEqual(pantry.items.count, 1)
        XCTAssertNotNil(pantry.errorMessage)
    }

    // MARK: Editing

    private func stocked(_ amount: PantryAmount = .quantity(6, .pc)) async -> PantryItem.ID {
        fake.saved = [PantryItem(id: UUID(), name: "Eggs", amount: amount, expiresOn: Day("2026-11-20"), isEstimated: true)]
        await pantry.load()
        return fake.saved[0].id
    }

    func testTapsInARowShowAtOnceAndAreSavedAsOneChange() async {
        let id = await stocked()
        for _ in 0..<3 { pantry.edit(id, PantryEdit(amount: pantry.item(id)!.amount.stepped(up: false))) }
        pantry.edit(id, PantryEdit(expiry: .on(Day("2026-11-10")!)))
        XCTAssertEqual(pantry.item(id)?.amount, .quantity(3, .pc))
        await pantry.waitForEdits()
        XCTAssertEqual(fake.edits, [PantryEdit(amount: .quantity(3, .pc), expiry: .on(Day("2026-11-10")!))])
        XCTAssertEqual(pantry.item(id)?.isEstimated, false)
    }

    func testAnEditThatCannotBeSavedIsTakenBack() async {
        let id = await stocked()
        fake.editError = URLError(.notConnectedToInternet)
        pantry.edit(id, PantryEdit(amount: .level(.low)))
        await pantry.waitForEdits()
        XCTAssertEqual(pantry.item(id)?.amount, .quantity(6, .pc))
        XCTAssertNotNil(pantry.errorMessage)
    }

    func testAnEditWhileTheLastOneIsBeingSavedWins() async {
        let id = await stocked()
        let pantry = pantry, fake = fake
        fake.whileWaiting = {
            fake.whileWaiting = nil
            await pantry.edit(id, PantryEdit(amount: .quantity(1, .pc)))
        }
        pantry.edit(id, PantryEdit(amount: .quantity(5, .pc)))
        await pantry.waitForEdits()
        XCTAssertEqual(pantry.item(id)?.amount, .quantity(1, .pc))
        XCTAssertEqual(fake.saved[0].amount, .quantity(1, .pc))
    }

    func testAFailedEditShowsWhatIsReallyThere() async {
        let id = await stocked()
        // Saved, and only the answer got lost.
        (fake.editError, fake.losesAnswers) = (URLError(.networkConnectionLost), true)
        pantry.edit(id, PantryEdit(amount: .quantity(2, .pc)))
        await pantry.waitForEdits()
        XCTAssertEqual(pantry.item(id)?.amount, .quantity(2, .pc))
        XCTAssertNil(pantry.errorMessage)
        // Not saved, and someone else changed it meanwhile.
        fake.losesAnswers = false
        fake.saved[0].stock.amount = .quantity(9, .pc)
        pantry.edit(id, PantryEdit(amount: .quantity(1, .pc)))
        await pantry.waitForEdits()
        XCTAssertEqual(pantry.item(id)?.amount, .quantity(9, .pc))
        XCTAssertNotNil(pantry.errorMessage)
        // Someone deleted it.
        fake.saved = []
        fake.editError = nil
        pantry.edit(id, PantryEdit(amount: .quantity(1, .pc)))
        await pantry.waitForEdits()
        XCTAssertNil(pantry.item(id))
        XCTAssertEqual(pantry.errorMessage, String(localized: "This item is gone"))
    }

    func testTryingASwipeAgainCanStillBeUndone() async {
        let id = await stocked(), toasts = ToastCenter()
        (fake.changeError, fake.losesAnswers) = (URLError(.networkConnectionLost), true)
        await pantry.take(pantry.items[0], .used, toasts: toasts)
        fake.changeError = nil
        toasts.toast?.action()
        await until { self.fake.batches.count == 2 && toasts.toast?.actionTitle == String(localized: "Undo") }
        XCTAssertEqual(fake.batches[0], fake.batches[1])
        toasts.toast?.action()
        await until { self.pantry.item(id)?.amount == .quantity(6, .pc) }
        XCTAssertEqual(fake.undone, [fake.batches[0]])
    }

    func testAnUndoThatFindsNothingSaysSo() async {
        _ = await stocked()
        await pantry.undo(UUID())
        XCTAssertNotNil(pantry.errorMessage)
    }

    func testNothingIsSaidAfterSigningOut() async {
        _ = await stocked()
        let toasts = ToastCenter(), pantry = pantry
        for error in [nil, URLError(.timedOut)] as [Error?] {
            fake.changeError = error
            let item = fake.saved[0]
            fake.whileWaiting = nil
            await pantry.load()
            fake.whileWaiting = { await pantry.reset() }
            await pantry.take(item, .used, toasts: toasts)
            XCTAssertNil(toasts.toast)
        }
    }

    func testARefreshKeepsAnEditThatIsNotSavedYet() async {
        let id = await stocked()
        pantry.edit(id, PantryEdit(amount: .quantity(2, .pc)))
        await pantry.load()
        XCTAssertEqual(pantry.item(id)?.amount, .quantity(2, .pc))
        await pantry.waitForEdits()
    }

    func testDeleting() async {
        let id = await stocked()
        fake.editError = URLError(.timedOut)
        var worked = await pantry.delete(id)
        XCTAssertFalse(worked)
        XCTAssertEqual(pantry.items.count, 1)
        fake.editError = nil
        worked = await pantry.delete(id)
        XCTAssertTrue(worked)
        XCTAssertTrue(pantry.items.isEmpty)
    }

    // MARK: Quick add

    func testReadingThenSaving() async {
        let add = QuickAddModel()
        fake.answer = .success([eggs])
        add.text = "  6 eggs \n"
        add.read(with: fake, items: pantry.items)
        XCTAssertEqual(add.phase, .reading)
        await add.wait()
        XCTAssertEqual(fake.texts, ["6 eggs"])
        XCTAssertEqual(add.phase, .checking)
        let batch = await add.save(to: pantry)
        XCTAssertEqual(fake.batches, [batch])
        XCTAssertEqual(fake.changes, [[.add(eggs)]])
    }

    func testAFailureKeepsTheTextAndCanBeRetried() async {
        let add = QuickAddModel()
        fake.answer = .failure(AIFailure.interrupted)
        add.text = "6 eggs"
        add.read(with: fake, items: pantry.items)
        await add.wait()
        XCTAssertEqual(add.phase, .failed(.interrupted))
        XCTAssertEqual(add.text, "6 eggs")
        fake.answer = .success([eggs])
        add.read(with: fake, items: pantry.items)
        await add.wait()
        XCTAssertEqual(add.drafts, [eggs])
    }

    func testGoingBackWhileReadingDropsTheAnswer() async {
        let add = QuickAddModel()
        fake.answer = .success([eggs])
        fake.whileWaiting = { await add.backToText() }
        add.text = "6 eggs"
        add.read(with: fake, items: pantry.items)
        await add.wait()
        XCTAssertEqual(add.phase, .typing)
        XCTAssertTrue(add.drafts.isEmpty)
        XCTAssertEqual(add.text, "6 eggs")
    }

    func testTheSameTextIsTheSameCallUntilItIsReadOrGivenUp() async {
        let add = QuickAddModel()
        add.text = "lapte"
        fake.answer = .failure(AIFailure.interrupted)
        for text in ["lapte", "lapte", "lapte, ouă"] {
            add.text = text
            add.read(with: fake, items: [])
            await add.wait()
        }
        XCTAssertEqual(fake.calls[0], fake.calls[1])
        XCTAssertNotEqual(fake.calls[1], fake.calls[2])
        add.backToText()
        await until { self.fake.stopped.count == 2 }
        XCTAssertEqual(fake.stopped, [fake.calls[0], fake.calls[2]])
        add.read(with: fake, items: [])
        await add.wait()
        XCTAssertNotEqual(fake.calls[2], fake.calls[3], "A stopped one stays stopped")
    }

    func testAFailedSaveKeepsTheItems() async {
        let add = QuickAddModel()
        add.drafts = [eggs]
        fake.changeError = URLError(.notConnectedToInternet)
        let batch = await add.save(to: pantry)
        XCTAssertNil(batch)
        XCTAssertNotNil(add.saveError)
        XCTAssertEqual(add.drafts, [eggs])
        XCTAssertTrue(add.canSave)
    }

    func testAnItemWithoutAnAmountOrANameCannotBeSaved() {
        let add = QuickAddModel()
        XCTAssertFalse(add.canSave)
        add.drafts = [eggs]
        XCTAssertTrue(add.canSave)
        add.drafts[0].amount = .quantity(0, .g)
        XCTAssertFalse(add.canSave)
        add.drafts[0].amount = .level(.out)
        XCTAssertTrue(add.canSave)
        add.drafts[0].rename("  ")
        XCTAssertFalse(add.canSave)
    }

    func testCorrectionsAreAboutWhatIsInThePantry() async {
        let milk = PantryItem(id: UUID(), productID: UUID(), name: "Lapte Zuzu", amount: .quantity(1, .l), expiresOn: nil, isEstimated: false)
        let old = PantryItem(id: UUID(), name: "Iaurt", amount: .quantity(1, .pc), expiresOn: Day("2026-10-30"), isEstimated: false)
        let new = PantryItem(id: UUID(), name: "Iaurt", amount: .quantity(4, .pc), expiresOn: Day("2026-11-20"), isEstimated: false)
        fake.saved = [milk, new, old]
        await pantry.load()
        fake.answer = .success([
            DraftItem(action: .used, name: "lapte", amount: .quantity(200, .ml), match: ProductMatch(id: milk.productID!, name: "Lapte Zuzu", score: 0.6)),
            DraftItem(action: .thrownAway, name: "iaurt", amount: .level(.out)),
            DraftItem(action: .used, name: "cafea", amount: .level(.out)),
            DraftItem(action: .set, name: "ouă", amount: .quantity(2, .pc)),
        ])
        let add = QuickAddModel()
        add.text = "…"
        add.read(with: fake, items: pantry.items)
        await add.wait()
        XCTAssertTrue(add.drafts[1].needsChoice)
        XCTAssertNil(add.drafts[2].change, "no coffee to use up")
        XCTAssertEqual(add.drafts[3].action, .add, "2 eggs left, and none there yet")
        XCTAssertEqual(add.changes.prefix(2), [.take(milk.id, .used, .quantity(200, .ml)), .take(old.id, .thrownAway, nil)])
        XCTAssertTrue(add.canSave)

        add.drafts[0].amount = .quantity(1, .pc)
        XCTAssertFalse(add.canSave, "pieces can't be taken from litres")
        add.drafts[0].setAction(.set)
        XCTAssertEqual(add.changes.first, .set(milk.id, .quantity(1, .pc)))
        add.drafts[1].target = milk
        XCTAssertFalse(add.canSave, "the same food twice")
    }

    func testARetryUsesTheSameBatch() async {
        let add = QuickAddModel()
        add.drafts = [eggs]
        fake.changeError = URLError(.networkConnectionLost)
        _ = await add.save(to: pantry)
        fake.changeError = nil
        let batch = await add.save(to: pantry)
        XCTAssertEqual(fake.batches, [batch, batch])
        XCTAssertTrue(fake.undone.isEmpty)
    }

    func testAnEditAfterALostAnswerIsSavedInstead() async {
        let add = QuickAddModel()
        add.drafts = [eggs]
        (fake.changeError, fake.losesAnswers) = (URLError(.networkConnectionLost), true)
        _ = await add.save(to: pantry)
        XCTAssertEqual(fake.saved.map(\.amount), [.quantity(6, .pc)], "It arrived")
        fake.changeError = nil
        add.drafts[0].amount = .quantity(10, .pc)
        let batch = await add.save(to: pantry)
        XCTAssertNotNil(batch)
        XCTAssertEqual(fake.undone, [fake.batches[0]])
        XCTAssertNotEqual(fake.batches[0], fake.batches[1])
        XCTAssertEqual(fake.saved.map(\.amount), [.quantity(10, .pc)])
        XCTAssertNil(add.abandon(), "Known to be saved")
    }

    func testLeavingAfterALostAnswerTakesItBack() async throws {
        let add = QuickAddModel()
        add.drafts = [eggs]
        (fake.changeError, fake.losesAnswers) = (URLError(.networkConnectionLost), true)
        _ = await add.save(to: pantry)
        let batch = try XCTUnwrap(add.abandon())
        await pantry.undo(batch, isKnown: false)
        XCTAssertTrue(fake.saved.isEmpty)
        XCTAssertNil(pantry.errorMessage)

        fake.losesAnswers = false
        fake.changeError = URLError(.notConnectedToInternet)
        _ = await add.save(to: pantry)
        XCTAssertNil(add.abandon(), "Never sent")
    }

    func testGoingBackKeepsTheCorrections() async {
        let add = QuickAddModel()
        fake.answer = .success([eggs])
        add.text = "6 eggs"
        add.read(with: fake, items: [])
        await add.wait()
        add.drafts[0].amount = .quantity(12, .pc)
        add.backToText()
        add.read(with: fake, items: [])
        XCTAssertEqual(add.phase, .checking)
        XCTAssertEqual(add.drafts.map(\.amount), [.quantity(12, .pc)])
        XCTAssertEqual(fake.texts.count, 1)
        add.backToText()
        add.text = "6 eggs, milk"
        add.read(with: fake, items: [])
        await add.wait()
        XCTAssertEqual(fake.texts.count, 2)
        XCTAssertEqual(add.drafts, [eggs])
    }

    func testOneFoodThatSomeoneDeletedDoesntBlockTheList() async {
        let milk = item("Lapte", .quantity(1, .l)), rice = item("Orez", .quantity(1, .kg)), other = item("Lapte", .quantity(2, .l))
        fake.saved = [milk, rice]
        await pantry.load()
        fake.answer = .success([
            DraftItem(action: .used, name: "lapte", amount: .level(.out)), DraftItem(action: .used, name: "orez", amount: .quantity(200, .g)),
        ])
        let add = QuickAddModel()
        add.text = "…"
        add.read(with: fake, items: pantry.items)
        await add.wait()
        var rough = rice
        rough.stock.amount = .level(.low)
        fake.saved = [rough, other]
        let failed = await add.save(to: pantry)
        XCTAssertNil(failed)
        XCTAssertNotNil(add.saveError)
        XCTAssertEqual(add.changes, [.take(other.id, .used, nil), .set(rice.id, .level(.low))])
        let batch = await add.save(to: pantry)
        XCTAssertNotNil(batch)
    }

    // MARK: Corrections about the right food

    private func item(_ name: String, _ amount: PantryAmount) -> PantryItem {
        PantryItem(id: UUID(), productID: UUID(), name: name, amount: amount, expiresOn: nil, isEstimated: false)
    }

    func testAnotherNameAsks() {
        func draft(_ name: String, about item: PantryItem, score: Double? = nil) -> DraftItem {
            var draft = DraftItem(
                action: .used, name: name, amount: .level(.out), match: score.map { ProductMatch(id: item.productID!, name: item.name, score: $0) })
            draft.look(in: [item])
            return draft
        }
        XCTAssertTrue(draft("unt de arahide", about: item("Unt", .quantity(1, .pc))).needsChoice)
        XCTAssertTrue(draft("lapte", about: item("Lapte de cocos", .quantity(1, .pc))).needsChoice)
        XCTAssertTrue(draft("smântână", about: item("Iaurt", .quantity(1, .pc)), score: 0.5).needsChoice)
        XCTAssertFalse(draft("OUA", about: item("Ouă", .quantity(6, .pc))).needsChoice)
        XCTAssertFalse(draft("zuzu", about: item("Lapte Zuzu", .quantity(1, .l)), score: 1).needsChoice)
        var butter = draft("unt de arahide", about: item("Unt", .quantity(1, .pc)))
        butter.target = nil
        XCTAssertNil(butter.change, "Not in the pantry")
        XCTAssertTrue(butter.needsChoice, "And it can be picked again")
    }

    func testPartOfFoodWithoutAnAmountAsksWhatIsLeft() {
        let milk = item("Lapte", .level(.have))
        var draft = DraftItem(action: .used, name: "lapte", amount: .quantity(200, .ml))
        draft.look(in: [milk])
        XCTAssertTrue(draft.isValid)
        XCTAssertEqual(draft.change, .set(milk.id, .level(.have)))
        draft.setAction(.used)
        XCTAssertEqual(draft.change, .take(milk.id, .used, nil))
    }

    func testTheTextLimitIsTheBackends() {
        let add = QuickAddModel()
        add.text = String(repeating: "a", count: 4000)
        XCTAssertTrue(add.canRead)
        add.text += "a"
        XCTAssertFalse(add.canRead)
    }
}

final class PantryItemTests: XCTestCase {
    private let today = Day("2026-10-30")!

    private func item(_ name: String, _ amount: PantryAmount, _ days: Int?) -> PantryItem {
        PantryItem(id: UUID(), name: name, amount: amount, expiresOn: days.map { today.adding(days: $0) }, isEstimated: false)
    }

    func testSectionsSortByExpiry() {
        let sections = PantrySection.sort([
            item("Rice", .quantity(1, .kg), nil), item("Eggs", .quantity(6, .pc), 21), item("Dill", .quantity(1, .pc), 2),
            item("Yogurt", .quantity(1, .pc), -1), item("Milk", .level(.have), 5), item("Salt", .level(.have), nil),
            item("Oil", .level(.out), 300), item("Butter", .quantity(0, .g), 1), item("Cream", .level(.out), 1),
        ], today: today)
        XCTAssertEqual(sections.map(\.section), [.useSoon, .thisWeek, .later, .staples, .out])
        XCTAssertEqual(sections.map { $0.items.map(\.name) }, [["Yogurt", "Dill"], ["Milk"], ["Eggs", "Rice"], ["Oil", "Salt"], ["Butter", "Cream"]])
    }

    func testRoughFoodThatRunsOutIsOfferedWhereverItShows() {
        let product = UUID()
        func oil(_ level: StockLevel) -> PantryItem {
            PantryItem(id: UUID(), productID: product, name: "Oil", amount: .level(level), expiresOn: nil, isEstimated: false)
        }
        let items = [
            item("Milk", .level(.low), 5), item("Flour", .level(.out), -3), item("Bread", .level(.have), 2), item("Salt", .level(.low), nil),
            item("Butter", .quantity(0, .g), 1), item("SALT", .level(.out), nil),
        ]
        XCTAssertEqual(PantrySection.runningOut(items).map(\.name), ["Milk", "Flour", "Salt"])
        XCTAssertEqual(PantrySection.runningOut([oil(.low)]).count, 1)
        XCTAssertEqual(PantrySection.runningOut([oil(.low), oil(.have)]), [], "Just bought")
    }

    func testAnExactAmountStartsWhereItWas() {
        func start(_ last: PantryAmount?, _ units: [PantryUnit?], _ category: String?) -> PantryAmount {
            .exactStart(last: last, history: units.map {
                PantryEvent(id: UUID(), reason: .corrected, change: nil, unit: nil, level: .have, unitBefore: $0, userID: nil, date: .now)
            }, category: category)
        }
        XCTAssertEqual(start(.quantity(350, .g), [], nil), .quantity(350, .g))
        XCTAssertEqual(start(nil, [nil, .kg], "drinks"), .unreadable(.kg))
        XCTAssertEqual(start(nil, [], "dry_goods"), .unreadable(.g))
        XCTAssertEqual(start(nil, [], nil), .unreadable(.pc))
        XCTAssertFalse(start(nil, [], nil).canBeSet)
        XCTAssertEqual(PantryAmount.unreadable(.g).text, String(localized: "No amount"), "Not -1 g")
        XCTAssertEqual(PantryAmount.unreadable(.g).spoken, String(localized: "No amount"))
    }

    func testFoodThatRanOutHidesOnceThereIsMore() {
        let product = UUID()
        func milk(_ value: Double) -> PantryItem {
            PantryItem(id: UUID(), productID: product, name: "Milk", amount: .quantity(value, .l), expiresOn: today, isEstimated: false)
        }
        XCTAssertEqual(PantrySection.sort([milk(0), milk(0)], today: today).map { $0.items.count }, [1])
        XCTAssertEqual(PantrySection.sort([milk(0), milk(1), milk(2)], today: today).map(\.section), [.useSoon])
        XCTAssertEqual(PantrySection.sort([milk(0), milk(1), milk(2)], today: today).map { $0.items.count }, [2])
    }

    func testFindingFoodByName() {
        let items = [item("Iaurt grecesc", .quantity(1, .pc), 5), item("Ouă", .quantity(6, .pc), 9), item("Unt", .quantity(1, .pc), 9)]
        func find(_ name: String) -> [String] { PantryMatch.find(name, productID: nil, in: items).map(\.name) }
        XCTAssertEqual(find("OUA"), ["Ouă"])
        XCTAssertEqual(find("iaurt"), ["Iaurt grecesc"])
        XCTAssertEqual(find("unt de arahide"), ["Unt"])
        XCTAssertEqual(find("untură"), [])
        XCTAssertEqual(find("!"), [])
    }

    func testHistoryAmounts() {
        func amount(_ reason: PantryEvent.Reason, _ change: Double?, _ unit: PantryUnit?, before: PantryUnit?, level: StockLevel? = nil) -> String? {
            PantryEvent(id: UUID(), reason: reason, change: change, unit: unit, level: level, unitBefore: before, userID: nil, date: .now).amount
        }
        XCTAssertEqual(amount(.used, -200, .g, before: .g), "−200 g")
        XCTAssertEqual(amount(.bought, 6, .pc, before: nil), "+6")
        XCTAssertEqual(amount(.corrected, 500, .ml, before: .l), "500 ml")
        XCTAssertEqual(amount(.corrected, nil, nil, before: .g, level: .low), StockLevel.low.title)
    }

    func testExpiryWords() {
        func text(_ days: Int, _ isEstimated: Bool = false) -> String {
            Expiry.text(today.adding(days: days), isEstimated: isEstimated, today: today)
        }
        XCTAssertEqual(text(-3, true), String(localized: "Expired"))
        XCTAssertEqual(text(0), String(localized: "Today"))
        XCTAssertEqual(text(1, true), "~" + String(localized: "Tomorrow"))
        XCTAssertEqual(text(4, true), "~" + String(localized: "\(4) days"))
        XCTAssertEqual(text(21, true), "~" + String(localized: "\(3) weeks"))
        XCTAssertEqual(text(150, true), "~" + String(localized: "\(5) months"))
        XCTAssertEqual(text(360, true), "~" + String(localized: "\(1) years"))
        XCTAssertFalse(text(21).contains("~"))
        XCTAssertTrue(text(80).contains("2027"))
    }

    func testAnotherNameDropsTheMatch() {
        var draft = DraftItem(name: "smântână", amount: .level(.have), match: ProductMatch(id: UUID(), name: "Smântână 20%", score: 0.7))
        XCTAssertTrue(draft.needsChoice)
        XCTAssertEqual(draft.title, "Smântână 20%")
        draft.rename("Smântână 20%")
        XCTAssertNotNil(draft.match, "writing the same name changes nothing")
        draft.usesMatch = false
        XCTAssertEqual(draft.title, "smântână")
        draft.rename("Iaurt")
        XCTAssertNil(draft.match)
        XCTAssertEqual(draft.title, "Iaurt")
    }

    func testAPickedDateIsNoEstimate() {
        var draft = DraftItem(name: "Dill", amount: .level(.have), expiresOn: today, isEstimated: true)
        draft.setExpiry(today)
        XCTAssertTrue(draft.isEstimated)
        draft.setExpiry(today.adding(days: 1))
        XCTAssertFalse(draft.isEstimated)
    }

    func testWhatIsSentToSave() throws {
        let match = ProductMatch(id: UUID(), name: "Smântână 20%", score: 0.7)
        var draft = DraftItem(name: "smântână", amount: .quantity(200, .g), expiresOn: today, isEstimated: true, match: match)
        func sent() throws -> [String: Any] {
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(PantryChangeBody(.add(draft)))) as! [String: Any]
        }
        var body = try sent()
        XCTAssertEqual(body["product_id"] as? String, match.id.uuidString)
        XCTAssertEqual(body["expires_on"] as? String, "2026-10-30")
        XCTAssertNil(body["level"])
        draft.usesMatch = false
        draft.amount = .level(.low)
        body = try sent()
        XCTAssertNil(body["product_id"])
        XCTAssertEqual(body["name"] as? String, "smântână")
        XCTAssertEqual(body["level"] as? String, "low")
        XCTAssertNil(body["quantity"])
        XCTAssertEqual(body["action"] as? String, "add")
    }

    func testSteps() {
        func steps(_ value: Double, _ unit: PantryUnit) -> [PantryAmount] {
            [false, true].map { PantryAmount.quantity(value, unit).stepped(up: $0) }
        }
        XCTAssertEqual(steps(6, .pc), [.quantity(5, .pc), .quantity(7, .pc)])
        XCTAssertEqual(steps(2.5, .pc), [.quantity(2, .pc), .quantity(3, .pc)])
        XCTAssertEqual(steps(0, .pc), [.quantity(0, .pc), .quantity(1, .pc)])
        XCTAssertEqual(steps(5, .g), [.quantity(0, .g), .quantity(10, .g)])
        XCTAssertEqual(steps(100, .g), [.quantity(90, .g), .quantity(150, .g)])
        XCTAssertEqual(steps(475, .ml), [.quantity(450, .ml), .quantity(500, .ml)])
        XCTAssertEqual(steps(1000, .g), [.quantity(950, .g), .quantity(1100, .g)])
        XCTAssertEqual(steps(0.3, .kg), [.quantity(0.2, .kg), .quantity(0.4, .kg)])
    }

    func testWhatIsSentToEdit() throws {
        func sent(_ edit: PantryEdit) throws -> NSDictionary {
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(edit)) as! NSDictionary
        }
        XCTAssertEqual(try sent(PantryEdit(amount: .quantity(2, .kg))), ["quantity": 2, "unit": "kg"])
        XCTAssertEqual(try sent(PantryEdit(amount: .level(.low), expiry: .on(today))), ["level": "low", "expires_on": "2026-10-30"])
        XCTAssertEqual(try sent(PantryEdit(expiry: .unknown)), ["expires_on": NSNull()])
    }

    func testTypedAmounts() {
        XCTAssertEqual(Amount.parse("1,5"), 1.5)
        XCTAssertEqual(Amount.parse(" 1.5 "), 1.5)
        for text in ["", "abc", "-1", "nan", "inf"] { XCTAssertNil(Amount.parse(text), text) }
        XCTAssertEqual(Amount.parse(Amount.editable(1250.5)), 1250.5)
    }
}
