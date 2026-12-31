import XCTest
@testable import Merinde

/// A receipt is saved once, and never lost without a word.
@MainActor
final class ReceiptsModelTests: XCTestCase {
    private let service = FakeReceiptService()
    private let store = PhoneStore(folder: .temporaryDirectory.appending(path: "receipts-\(UUID().uuidString)"))
    private let settings = UserDefaults(suiteName: "receipts-tests")!
    private let home = HouseholdInfo(id: UUID(), name: "A", members: [], currentUserID: UUID())
    private var news: [ReceiptsModel.News] = []
    private lazy var model = make()

    private func make(retryTime: Duration = .seconds(60)) -> ReceiptsModel {
        let model = ReceiptsModel(service: service, store: store, settings: settings, retryTime: retryTime)
        model.onNews = { [weak self] in self?.news.append($0) }
        model.start(for: home)
        return model
    }

    override func tearDown() {
        store.erase("receipts.json")
        settings.removePersistentDomain(forName: "receipts-tests")
    }

    /// Reads one, and has it on screen to check.
    @discardableResult
    private func read(_ draft: ReceiptDraft = FakeReceiptService.draft()) async -> ReceiptDraft.ID {
        service.reading = draft
        model.startScan()
        model.setPhotos([Data([1])])
        model.read()
        await model.wait()
        XCTAssertEqual(model.shown, draft.id)
        return draft.id
    }

    // MARK: Reading

    func testReadingKeepsTheReceiptAndDropsThePhotos() async {
        let id = await read()
        XCTAssertEqual(model.draft(id)?.status, .checking)
        XCTAssertNil(model.scan)
        XCTAssertEqual(make().drafts.map(\.id), [id], "It is on the phone")
    }

    func testOneToFourPhotos() {
        model.startScan()
        XCTAssertFalse(model.canRead)
        model.setPhotos(Array(repeating: Data([1]), count: 5))
        XCTAssertFalse(model.canRead)
        model.read()
        XCTAssertEqual(model.scan?.phase, .choosing)
        model.setPhotos(Array(repeating: Data([1]), count: 4))
        XCTAssertTrue(model.canRead)
    }

    func testTryingAgainIsTheSameRequest() async {
        service.readError = URLError(.timedOut)
        model.startScan()
        model.setPhotos([Data([1])])
        model.read()
        await model.wait()
        XCTAssertEqual(model.scan?.phase, .failed(.interrupted))
        service.readError = nil
        model.read()
        await model.wait()
        XCTAssertEqual(service.calls.count, 2)
        XCTAssertEqual(service.calls[0], service.calls[1])
        XCTAssertEqual(model.drafts.count, 1)
    }

    func testAnUnusableAnswerIsAskedForAnew() async {
        service.readError = AIFailure.unusableAnswer
        model.startScan()
        model.setPhotos([Data([1])])
        model.read()
        await model.wait()
        model.read()
        await model.wait()
        XCTAssertNotEqual(service.calls[0].id, service.calls[1].id)
    }

    func testAPhotoOfSomethingElse() async {
        service.reading = nil
        model.startScan()
        model.setPhotos([Data([1])])
        model.read()
        await model.wait()
        XCTAssertEqual(model.scan?.phase, .notReceipt)
        XCTAssertTrue(model.drafts.isEmpty)
        XCTAssertTrue(news.isEmpty, "It is on screen")
    }

    func testStoppingIsToldToTheBackendAndItsAnswerIsDropped() async {
        let gate = Gate()
        service.meanwhile = { await gate.wait() }
        model.startScan()
        model.setPhotos([Data([1])])
        model.read()
        await until { service.calls.count == 1 }
        model.stopReading()
        gate.open()
        await until { !service.stopped.isEmpty }
        await model.wait()
        XCTAssertEqual(service.stopped, service.calls)
        XCTAssertTrue(model.drafts.isEmpty)
        XCTAssertEqual(model.scan?.phase, .choosing)
        XCTAssertEqual(model.scan?.photos.count, 1)
    }

    func testClosingTheSheetGoesOnReadingAndTellsWhenItIsReady() async {
        let gate = Gate()
        service.meanwhile = { await gate.wait() }
        model.startScan()
        model.setPhotos([Data([1])])
        model.read()
        model.sheetClosed()
        gate.open()
        await model.wait()
        XCTAssertEqual(news, [.read(model.drafts[0].id)])
        XCTAssertNil(model.shown)
        model.open(model.drafts[0].id)
        XCTAssertTrue(model.isSheetShown)
    }

    func testAReadingEndsWithTheSession() async {
        let gate = Gate()
        service.meanwhile = { await gate.wait() }
        model.startScan()
        model.setPhotos([Data([1])])
        model.read()
        await until { service.calls.count == 1 }
        model.reset()
        model.start(for: HouseholdInfo(id: UUID(), name: "B", members: [], currentUserID: UUID()))
        gate.open()
        for _ in 0..<200 { await Task.yield() }
        XCTAssertTrue(model.drafts.isEmpty, "The next person never sees it")
    }

    // MARK: Saving

    func testSaving() async {
        let id = await read()
        let saved = expectation(description: "told")
        model.onSaved = { receipt in
            XCTAssertEqual(receipt.info.id, id)
            saved.fulfill()
        }
        await model.save(id)
        await fulfillment(of: [saved], timeout: 1)
        XCTAssertTrue(model.drafts.isEmpty)
        XCTAssertEqual(model.receipts.map(\.id), [id])
        XCTAssertTrue(make().drafts.isEmpty)
    }

    func testADoubleTapSavesOnce() async {
        let id = await read()
        async let first: Void = model.save(id)
        async let second: Void = model.save(id)
        _ = await (first, second)
        XCTAssertEqual(service.sent.count, 1)
    }

    func testNothingIsSentTwiceAtTheSameTime() async {
        let id = await read()
        let gate = Gate()
        service.meanwhile = { await gate.wait() }
        let saving = Task { await model.save(id) }
        await until { service.sent.count == 1 }
        // The app comes back to the front.
        let loading = Task { await model.load() }
        for _ in 0..<200 { await Task.yield() }
        XCTAssertEqual(service.sent.count, 1)
        gate.open()
        await saving.value
        await loading.value
        XCTAssertEqual(service.sent.count, 1)
    }

    func testALostAnswerIsSentAgainUnderTheSameID() async {
        let id = await read()
        service.losesAnswer = true
        await model.save(id)
        XCTAssertEqual(model.draft(id)?.status, .waiting)
        XCTAssertEqual(model.draft(id)?.mayBeSaved, true)
        model.open(id)
        model.change(id) { $0.chain = "Kaufland" }
        XCTAssertEqual(model.draft(id)?.chain, "Lidl", "What may be saved can't be changed")
        await model.send()
        XCTAssertEqual(service.sent.map(\.id), [id, id])
        XCTAssertEqual(service.saved.count, 1)
        XCTAssertTrue(model.drafts.isEmpty)
    }

    func testWithoutInternetItWaitsOnThePhoneAndGoesLater() async {
        let id = await read()
        service.saveErrors = [URLError(.notConnectedToInternet)]
        await model.save(id)
        XCTAssertEqual(model.draft(id)?.status, .waiting)
        XCTAssertEqual(model.draft(id)?.mayBeSaved, false)
        // iOS ends the app, and it starts again.
        model = make()
        XCTAssertEqual(model.draft(id)?.status, .waiting)
        await model.load()
        XCTAssertEqual(service.saved.map(\.info.id), [id])
        XCTAssertTrue(model.drafts.isEmpty)
    }

    func testItMayBeSavedFromTheMomentItGoesOut() async {
        let id = await read()
        let gate = Gate()
        service.meanwhile = { await gate.wait() }
        let saving = Task { await model.save(id) }
        await until { service.sent.count == 1 }
        let kept = make().draft(id)
        XCTAssertEqual(kept?.mayBeSaved, true, "The app may end here")
        gate.open()
        await saving.value
    }

    func testWhatNeverWentOutCanStillBeChanged() async {
        let id = await read()
        service.saveErrors = [URLError(.notConnectedToInternet)]
        await model.save(id)
        model.open(id)
        XCTAssertEqual(model.draft(id)?.status, .checking)
        model.change(id) { $0.chain = "Kaufland" }
        XCTAssertEqual(model.draft(id)?.chain, "Kaufland")
    }

    func testItIsSentAgainByItself() async {
        model = make(retryTime: .milliseconds(5))
        let id = await read()
        service.saveErrors = [APIError.later(nil, after: nil)]
        await model.save(id)
        XCTAssertEqual(model.drafts.count, 1)
        for _ in 0..<200 where !model.drafts.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(service.saved.map(\.info.id), [id])
    }

    func testOneThatCantBeSavedDoesNotStopTheOthers() async {
        let first = await read(), second = await read()
        service.saveErrors = [URLError(.notConnectedToInternet), URLError(.notConnectedToInternet)]
        await model.save(first)
        await model.save(second)
        service.saveErrors = [APIError.refused(.init(rawValue: "invalid_request"))]
        await model.load()
        XCTAssertEqual(service.saved.count, 1)
        XCTAssertEqual(model.drafts.count, 1)
        XCTAssertEqual(model.drafts[0].status, .checking)
        XCTAssertTrue(model.drafts[0].isRefused)
    }

    // MARK: Refusals

    func testOneThatIsSavedAlreadyIsAskedAbout() async {
        let id = await read(), other = FakeReceiptService.receipt()
        service.saved = [other]
        service.saveErrors = [APIError.refused(.init(rawValue: "receipt_exists", about: other.info.id))]
        await model.save(id)
        XCTAssertEqual(model.draft(id)?.status, .checking)
        XCTAssertEqual(model.draft(id)?.mayBeSaved, false)
        XCTAssertEqual(model.draft(id)?.twin?.id, other.info.id)
        await model.findTwin(of: id)
        XCTAssertEqual(model.draft(id)?.twin?.info, other.info)
        model.change(id) { $0.isAnother() }
        await model.save(id)
        XCTAssertEqual(service.sent.map(\.savesAnyway), [false, true])
        XCTAssertEqual(service.sent.map(\.id), [id, id])
        XCTAssertTrue(model.drafts.isEmpty)
    }

    func testOnlyTheLinesOfAMissingProductAreAskedAbout() async {
        let gone = FakeReceiptService.line("Unt"), fine = FakeReceiptService.line("Lapte")
        let id = await read(FakeReceiptService.draft([gone, fine]))
        service.saveErrors = [APIError.refused(.init(rawValue: "unknown_product", about: gone.product!.id))]
        await model.save(id)
        XCTAssertEqual(model.draft(id)?.toCheck.map(\.id), [gone.id])
        XCTAssertEqual(model.draft(id)?.canSave, false)
        await model.save(id)
        XCTAssertEqual(service.sent.count, 1)
    }

    func testAMissingProductWithoutItsNameMayBeAnyOfThem() async {
        let id = await read(FakeReceiptService.draft([FakeReceiptService.line(), FakeReceiptService.line()]))
        service.saveErrors = [APIError.refused(.unknownProduct)]
        await model.save(id)
        XCTAssertEqual(model.draft(id)?.toCheck.count, 2)
    }

    func testADeletedOneIsForgottenAndSaid() async {
        let id = await read()
        service.saveErrors = [APIError.refused(.gone)]
        await model.save(id)
        XCTAssertTrue(model.drafts.isEmpty)
        XCTAssertEqual(news, [.deleted])
        XCTAssertTrue(model.receipts.isEmpty)
    }

    func testARefusalAwayFromTheSheetIsSaid() async {
        let id = await read()
        service.saveErrors = [URLError(.notConnectedToInternet), APIError.tooLarge]
        await model.save(id)
        model.sheetClosed()
        await model.load()
        XCTAssertEqual(news, [.needsLook(id)])
        XCTAssertEqual(model.draft(id)?.isRefused, true)
        model.change(id) { $0.chain = "Penny" }
        XCTAssertEqual(model.draft(id)?.isRefused, false)
    }

    func testItWaitsWhileThePersonIsSignedOut() async {
        let id = await read()
        service.saveErrors = [APIError.signedOut]
        await model.save(id)
        XCTAssertEqual(model.draft(id)?.status, .waiting)
        XCTAssertEqual(model.draft(id)?.mayBeSaved, false)
        model.pause()
        XCTAssertTrue(model.drafts.isEmpty)
        model.start(for: home)
        XCTAssertEqual(model.drafts.map(\.id), [id])
    }

    func testAnotherPersonNeverGetsIt() async {
        await read()
        model.pause()
        let other = HouseholdInfo(id: home.id, name: "A", members: [], currentUserID: UUID())
        model.start(for: other)
        XCTAssertTrue(model.drafts.isEmpty)
        model.pause()
        model.start(for: home)
        XCTAssertTrue(model.drafts.isEmpty, "And it is gone from the phone")
    }

    func testAnAnswerAfterSigningOutIsDropped() async {
        let id = await read()
        let gate = Gate()
        service.meanwhile = { await gate.wait() }
        var isTold = false
        model.onSaved = { _ in isTold = true }
        let saving = Task { await model.save(id) }
        await until { service.sent.count == 1 }
        model.reset()
        gate.open()
        await saving.value
        for _ in 0..<50 { await Task.yield() }
        XCTAssertTrue(model.receipts.isEmpty)
        XCTAssertFalse(isTold)
    }

    // MARK: Throwing away

    func testThrowingAwayWhatWasNeverSentAsksNobody() async {
        let id = await read()
        let isGone = await model.discard(id)
        XCTAssertTrue(isGone)
        XCTAssertTrue(service.deleted.isEmpty)
        XCTAssertTrue(make().drafts.isEmpty)
    }

    func testThrowingAwayWhatMayBeSavedDeletesItThere() async {
        let id = await read()
        service.losesAnswer = true
        await model.save(id)
        service.deleteError = URLError(.notConnectedToInternet)
        var isGone = await model.discard(id)
        XCTAssertFalse(isGone)
        XCTAssertEqual(model.drafts.count, 1, "Else it would come back as a saved one")
        service.deleteError = nil
        isGone = await model.discard(id)
        XCTAssertTrue(isGone)
        XCTAssertEqual(service.deleted.map(\.undoPantry), [true])
        XCTAssertTrue(service.saved.isEmpty)
        XCTAssertTrue(model.drafts.isEmpty)
    }

    func testThrowingAwayWaitsForWhatIsOnItsWay() async {
        let id = await read()
        let gate = Gate()
        service.meanwhile = { await gate.wait() }
        let saving = Task { await model.save(id) }
        await until { service.sent.count == 1 }
        let discarding = Task { await model.discard(id) }
        for _ in 0..<50 { await Task.yield() }
        XCTAssertTrue(service.deleted.isEmpty)
        gate.open()
        await saving.value
        let isGone = await discarding.value
        XCTAssertTrue(isGone)
        XCTAssertTrue(service.saved.isEmpty)
        XCTAssertTrue(model.receipts.isEmpty)
    }

    // MARK: The saved ones

    func testAListThatWasOnItsWayDoesNotHideWhatWasSaved() async {
        let id = await read()
        let gate = Gate()
        service.meanwhile = { await gate.wait() }
        let loading = Task { await model.load() }
        await until { service.pages.count == 1 }
        await model.save(id)
        gate.open()
        await loading.value
        XCTAssertEqual(model.receipts.map(\.id), [id])
        XCTAssertEqual(service.pages.count, 2, "It is read again")
    }

    /// What was spent is asked for again when it goes up.
    func testTheRevisionGoesUpWhenAReceiptComesOrGoes() async {
        let first = FakeReceiptService.receipt(day: Day("2026-10-01")!)
        service.saved = [first]
        await model.load()
        await model.load()
        XCTAssertEqual(model.revision, 0, "Nothing happened")
        let newer = FakeReceiptService.receipt(day: Day("2026-10-02")!)
        service.saved = [newer, first]
        await model.load()
        XCTAssertEqual(model.revision, 1, "Someone else saved one")
        service.saved = [newer]
        await model.load()
        XCTAssertEqual(model.revision, 2, "And deleted the oldest")
        await model.save(await read())
        XCTAssertEqual(model.revision, 3)
        _ = await model.delete(newer.info.id, undoPantry: false)
        XCTAssertEqual(model.revision, 4)
    }

    func testAFailedRefreshKeepsTheList() async {
        service.saved = [FakeReceiptService.receipt()]
        await model.load()
        XCTAssertEqual(model.state, .loaded)
        service.listError = URLError(.notConnectedToInternet)
        await model.load()
        XCTAssertEqual(model.receipts.count, 1)
        XCTAssertEqual(model.state, .loaded)
        XCTAssertNotNil(model.errorMessage)
    }

    func testAFirstLoadThatFailsSaysSo() async {
        service.listError = APIError.later(nil, after: nil)
        await model.load()
        guard case .failed = model.state else { return XCTFail("\(model.state)") }
    }

    func testMoreComesAfterTheLastOne() async {
        let newest = FakeReceiptService.receipt(day: Day("2026-10-02")!), older = FakeReceiptService.receipt(day: Day("2026-10-01")!)
        service.saved = [newest]
        service.hasMore = true
        await model.load()
        service.saved = [newest, older]
        service.hasMore = false
        await model.loadMore()
        XCTAssertEqual(service.pages, [nil, newest.info.id])
        XCTAssertEqual(model.receipts, [newest.info, older.info], "None twice")
        await model.loadMore()
        XCTAssertEqual(service.pages.count, 2)
    }

    func testDeletingASavedOne() async {
        let receipt = FakeReceiptService.receipt()
        service.saved = [receipt]
        await model.load()
        service.deleteError = URLError(.timedOut)
        var isGone = await model.delete(receipt.info.id, undoPantry: false)
        XCTAssertFalse(isGone)
        XCTAssertEqual(model.receipts.count, 1)
        service.deleteError = nil
        isGone = await model.delete(receipt.info.id, undoPantry: false)
        XCTAssertTrue(isGone)
        XCTAssertTrue(model.receipts.isEmpty)
        XCTAssertEqual(service.deleted.map(\.undoPantry), [false])
    }

    func testANewOneGoesWhereItsDayIs() async {
        service.saved = [FakeReceiptService.receipt(day: Day("2099-10-02")!), FakeReceiptService.receipt(day: Day("2020-10-01")!)]
        await model.load()
        let id = await read()
        await model.save(id)
        XCTAssertEqual(model.receipts.map(\.id).firstIndex(of: id), 1)
    }

    // MARK: How prices are shared

    func testHowPricesAreSharedIsShownOncePerPerson() {
        XCTAssertFalse(model.knowsSharing)
        model.acceptSharing()
        XCTAssertTrue(make().knowsSharing)
        model.reset()
        model.start(for: HouseholdInfo(id: home.id, name: "A", members: [], currentUserID: UUID()))
        XCTAssertFalse(model.knowsSharing)
    }
}
