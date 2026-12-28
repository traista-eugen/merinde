import XCTest
@testable import Merinde

@MainActor
final class PantryModelTests: XCTestCase {
    private let fake = FakePantryService()
    private lazy var pantry = PantryModel(service: fake, editDelay: .milliseconds(20))
    private let household = UUID()
    private let eggs = DraftItem(name: "Eggs", amount: .quantity(6, .pc))

    func testAddedItemsShowAtOnceAndCanBeUndone() async throws {
        await pantry.load()
        let ids = try await pantry.add([eggs, DraftItem(name: "Rice", amount: .level(.low))], household: household)
        XCTAssertEqual(pantry.items.map(\.name), ["Eggs", "Rice"])
        await pantry.undoAdd(ids)
        XCTAssertEqual(fake.undone, ids)
        XCTAssertTrue(pantry.items.isEmpty)
    }

    func testAFailedUndoKeepsTheItemsAndSaysSo() async throws {
        fake.saved = [PantryItem(id: UUID(), name: "Eggs", amount: .level(.have), expiresOn: nil, isEstimated: false)]
        await pantry.load()
        fake.undoError = URLError(.notConnectedToInternet)
        await pantry.undoAdd(pantry.items.map(\.id))
        XCTAssertEqual(pantry.items.count, 1)
        XCTAssertNotNil(pantry.errorMessage)
    }

    func testALoadThatStartedBeforeAnAddDoesNotHideTheNewItem() async throws {
        let pantry = pantry, eggs = eggs, household = household, fake = fake
        fake.whileWaiting = {
            fake.whileWaiting = nil
            _ = try await pantry.add([eggs], household: household)
            fake.saved = await pantry.items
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
        add.read(with: fake, household: household)
        XCTAssertEqual(add.phase, .reading)
        await add.wait()
        XCTAssertEqual(fake.texts, ["6 eggs"])
        XCTAssertEqual(add.phase, .checking)
        let ids = await add.save(to: pantry, household: household)
        XCTAssertEqual(ids?.count, 1)
        XCTAssertEqual(fake.added, [[eggs]])
    }

    func testAFailureKeepsTheTextAndCanBeRetried() async {
        let add = QuickAddModel()
        fake.answer = .failure(AIFailure.interrupted)
        add.text = "6 eggs"
        add.read(with: fake, household: household)
        await add.wait()
        XCTAssertEqual(add.phase, .failed(.interrupted))
        XCTAssertEqual(add.text, "6 eggs")
        fake.answer = .success([eggs])
        add.read(with: fake, household: household)
        await add.wait()
        XCTAssertEqual(add.drafts, [eggs])
    }

    func testGoingBackWhileReadingDropsTheAnswer() async {
        let add = QuickAddModel()
        fake.answer = .success([eggs])
        fake.whileWaiting = { await add.backToText() }
        add.text = "6 eggs"
        add.read(with: fake, household: household)
        await add.wait()
        XCTAssertEqual(add.phase, .typing)
        XCTAssertTrue(add.drafts.isEmpty)
        XCTAssertEqual(add.text, "6 eggs")
    }

    func testAFailedSaveKeepsTheItems() async {
        let add = QuickAddModel()
        add.drafts = [eggs]
        fake.addError = URLError(.notConnectedToInternet)
        let ids = await add.save(to: pantry, household: household)
        XCTAssertNil(ids)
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

    func testTheBackendsAnswerBecomesDrafts() throws {
        let id = UUID()
        let json = """
            {"items":[{"name":"ouă","quantity":6,"unit":"pc","level":null,"expires_on":"2026-11-27","expiry_estimated":true,
            "product":{"id":"\(id)","name":"Ouă","default_unit":"pc","score":1}},
            {"name":"orez","quantity":null,"unit":null,"level":"low","expires_on":null,"expiry_estimated":false,"product":null}],
            "usage":{"input_tokens":1}}
            """
        let drafts = try JSONDecoder().decode(PantryParseReply.self, from: Data(json.utf8)).items.map(\.draft)
        XCTAssertEqual(drafts.map(\.title), ["Ouă", "orez"])
        XCTAssertEqual(drafts.map(\.amount), [.quantity(6, .pc), .level(.low)])
        XCTAssertFalse(drafts[0].needsChoice)
        XCTAssertTrue(drafts[0].isEstimated)
    }

    func testWhatIsSentToSave() throws {
        let match = ProductMatch(id: UUID(), name: "Smântână 20%", score: 0.7)
        var draft = DraftItem(name: "smântână", amount: .quantity(200, .g), expiresOn: today, isEstimated: true, match: match)
        func sent() throws -> [String: Any] {
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(NewPantryItem(draft))) as! [String: Any]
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

    func testAPantryRow() throws {
        let json = """
            {"id":"\(UUID())","quantity":500,"unit":"g","level":null,"expires_on":"2026-11-02","expiry_estimated":true,
            "product":{"canonical_name":"Spanac","category":"vegetables_fresh"}}
            """
        let item = try JSONDecoder().decode(PantryItemRow.self, from: Data(json.utf8)).item
        XCTAssertEqual(item.name, "Spanac")
        XCTAssertEqual(item.stock, PantryStock(amount: .quantity(500, .g), expiresOn: Day("2026-11-02"), isEstimated: true))
        XCTAssertNotNil(item.category.flatMap(FoodCategory.title))
    }

    func testTypedAmounts() {
        XCTAssertEqual(Amount.parse("1,5"), 1.5)
        XCTAssertEqual(Amount.parse(" 1.5 "), 1.5)
        for text in ["", "abc", "-1", "nan", "inf"] { XCTAssertNil(Amount.parse(text), text) }
        XCTAssertEqual(Amount.parse(Amount.editable(1250.5)), 1250.5)
    }
}
