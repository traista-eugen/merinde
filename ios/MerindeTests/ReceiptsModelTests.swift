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

    func testASecondScanOrNewPhotosWaitForTheOneBeingRead() async {
        let gate = Gate()
        service.meanwhile = { await gate.wait() }
        model.startScan()
        model.setPhotos([Data([1])])
        model.read()
        await until { service.calls.count == 1 }
        model.startScan()
        model.setPhotos([Data([2])])
        model.throwPhotosAway()
        model.read()
        XCTAssertEqual(model.scan?.phase, .reading)
        XCTAssertEqual(model.scan?.photos, [Data([1])])
        gate.open()
        await model.wait()
        XCTAssertEqual(service.calls.count, 1)
        XCTAssertEqual(model.drafts.count, 1)
    }

    func testAReadingThatEndsWhileAnotherReceiptIsOpen() async {
        let first = await read()
        service.reading = FakeReceiptService.draft()
        let gate = Gate()
        service.meanwhile = { await gate.wait() }
        model.startScan()
        model.setPhotos([Data([1])])
        model.read()
        await until { service.calls.count == 2 }
        model.open(first)
        gate.open()
        await model.wait()
        XCTAssertEqual(model.shown, first, "It stays what the person looks at")
        XCTAssertEqual(news, [.read(service.reading!.id)])
    }

    func testPhotosStayUntilTheyAreReadOrThrownAway() async {
        model.startScan()
        model.sheetClosed()
        XCTAssertNil(model.scan, "Nothing to keep")
        model.startScan()
        model.setPhotos([Data([1])])
        model.sheetClosed()
        model.startScan()
        XCTAssertEqual(model.scan?.photos, [Data([1])])
        let gate = Gate()
        service.meanwhile = { await gate.wait() }
        model.read()
        await until { service.calls.count == 1 }
        model.stopReading()
        model.sheetClosed()
        XCTAssertEqual(model.scan?.photos, [Data([1])])
        gate.open()
        model.throwPhotosAway()
        XCTAssertNil(model.scan)
    }

    func testPhotosThatAreReadyAfterClosingAreKept() {
        model.startScan()
        model.sheetClosed()
        model.setPhotos([Data([1])])
        XCTAssertEqual(model.scan?.photos.count, 1)
        model.pause()
        model.setPhotos([Data([1])])
        XCTAssertNil(model.scan, "Nobody is signed in")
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

    func testSavingOneDoesNotWaitForAnother() async {
        let first = await read(), second = await read()
        service.saveErrors = [URLError(.notConnectedToInternet)]
        await model.save(first)
        let gate = Gate()
        service.meanwhile = { await gate.wait() }
        let sending = Task { await model.send() }
        await until { service.sent.count == 2 }
        await model.save(second)
        XCTAssertEqual(model.drafts.map(\.id), [first], "The first one still has no answer")
        gate.open()
        await sending.value
        XCTAssertTrue(model.drafts.isEmpty)
        XCTAssertEqual(service.sent.map(\.id), [first, first, second])
    }

    func testWhatIsSavedWhileSomebodyLooksClosesTheSheetAndNeverOpensTheCamera() async {
        let id = await read()
        service.saveErrors = [URLError(.notConnectedToInternet)]
        await model.save(id)
        model.open(id)
        XCTAssertEqual(model.sheetContent, .receipt(model.drafts[0]))
        await model.send()
        XCTAssertTrue(model.drafts.isEmpty)
        XCTAssertFalse(model.isSheetShown)
        XCTAssertEqual(model.sheetContent, .nothing)
        model.sheetClosed()
        model.startScan()
        XCTAssertEqual(model.sheetContent, .scan)
    }

    func testAnotherReceiptThatIsSavedLeavesTheSheetOpen() async {
        let waiting = await read()
        service.saveErrors = [URLError(.notConnectedToInternet)]
        await model.save(waiting)
        let open = await read()
        await model.send()
        XCTAssertEqual(model.drafts.map(\.id), [open])
        XCTAssertTrue(model.isSheetShown)
    }

    func testALostAnswerStillCountsWhenTheNextTryNeverGoesOut() async {
        for error in [URLError(.notConnectedToInternet), APIError.signedOut, APIError.noHousehold] as [Error] {
            let id = await read()
            service.losesAnswer = true
            await model.save(id)
            service.saveErrors = [error]
            await model.send()
            XCTAssertEqual(model.draft(id)?.mayBeSaved, true, "\(error)")
            XCTAssertEqual(model.draft(id)?.canBeTakenBack, false)
            await model.send()
            XCTAssertNil(model.draft(id))
        }
    }

    func testOneServerErrorDoesNotStopTheOthers() async {
        let first = await read(), second = await read()
        service.saveErrors = [URLError(.notConnectedToInternet), URLError(.notConnectedToInternet)]
        await model.save(first)
        await model.save(second)
        service.saveErrors = [APIError.later(nil, after: nil)]
        await model.send()
        XCTAssertEqual(service.saved.count, 1)
        XCTAssertEqual(model.drafts.count, 1)
    }

    func testAnAnswerNobodyCanReadIsNotAskedForAgainAndAgain() async {
        model = make(retryTime: .milliseconds(1))
        let id = await read()
        service.saveErrors = [APIError.unreadable]
        await model.save(id)
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(service.sent.count, 1)
        await model.load()
        XCTAssertTrue(model.drafts.isEmpty)
    }

    func testAPhoneThatCantKeepItSaysSo() async throws {
        let id = await read()
        XCTAssertTrue(model.isKept)
        // A file where the folder should be.
        try FileManager.default.removeItem(at: store.folder)
        try Data().write(to: store.folder)
        defer { try? FileManager.default.removeItem(at: store.folder) }
        model.change(id) { $0.chain = "Penny" }
        XCTAssertFalse(model.isKept)
        XCTAssertEqual(model.draft(id)?.chain, "Penny")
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
        model.takeBack(id)
        XCTAssertEqual(model.draft(id)?.status, .checking)
        model.change(id) { $0.chain = "Kaufland" }
        XCTAssertEqual(model.draft(id)?.chain, "Kaufland")
    }

    func testWhatMayBeSavedCantBeTakenBack() async {
        let id = await read()
        service.losesAnswer = true
        await model.save(id)
        model.takeBack(id)
        XCTAssertEqual(model.draft(id)?.status, .waiting)
    }

    func testLookingAtOneThatWaitsChangesNothing() async {
        let id = await read()
        service.saveErrors = [URLError(.notConnectedToInternet)]
        await model.save(id)
        model.open(id)
        XCTAssertEqual(model.draft(id)?.status, .waiting)
        model.sheetClosed()
        await model.load()
        XCTAssertEqual(service.saved.map(\.info.id), [id], "It is still sent by itself")
    }

    func testItIsSentAgainByItself() async {
        model = make(retryTime: .milliseconds(5))
        // The shop's signal is weak: the phone thinks it has internet, so no new connection wakes the app.
        for error in [APIError.later(nil, after: nil), URLError(.notConnectedToInternet), URLError(.timedOut)] as [Error] {
            let id = await read(FakeReceiptService.draft())
            service.saveErrors = [error]
            await model.save(id)
            XCTAssertEqual(model.drafts.count, 1)
            for _ in 0..<200 where !model.drafts.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(service.saved.last?.info.id, id, "\(error)")
        }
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

    func testAnotherHouseholdNeverGetsIt() async {
        await read()
        model.pause()
        model.start(for: HouseholdInfo(id: UUID(), name: "B", members: [], currentUserID: home.currentUserID))
        XCTAssertTrue(model.drafts.isEmpty)
    }

    func testHowManySigningOutWouldLose() async {
        XCTAssertEqual(model.unsent(of: home.currentUserID), 0)
        await read()
        await read()
        XCTAssertEqual(model.unsent(of: home.currentUserID), 2)
        XCTAssertEqual(model.unsent(of: UUID()), 0)
        XCTAssertEqual(model.unsent(of: nil), 0)
        // The household isn't read yet.
        model.pause()
        XCTAssertEqual(model.unsent(of: home.currentUserID), 2)
        XCTAssertEqual(model.unsent(of: UUID()), 0)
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

    func testWhatIsBeingThrownAwayIsNotSentAgain() async {
        let id = await read()
        // It never got there, and nobody knows.
        service.saveErrors = [URLError(.timedOut)]
        await model.save(id)
        XCTAssertEqual(model.draft(id)?.mayBeSaved, true)
        let gate = Gate()
        service.meanwhile = { await gate.wait() }
        let discarding = Task { await model.discard(id) }
        for _ in 0..<50 { await Task.yield() }
        // The timer, or the network is back.
        await model.send()
        XCTAssertEqual(service.sent.count, 1)
        gate.open()
        let isGone = await discarding.value
        XCTAssertTrue(isGone)
        await model.send()
        XCTAssertTrue(service.saved.isEmpty)
        XCTAssertTrue(model.drafts.isEmpty)
    }

    func testWhatCouldNotBeThrownAwayIsSentAgain() async {
        model = make(retryTime: .milliseconds(5))
        let id = await read()
        service.saveErrors = [APIError.unreadable]
        await model.save(id)
        service.deleteError = URLError(.notConnectedToInternet)
        let isGone = await model.discard(id)
        XCTAssertFalse(isGone)
        for _ in 0..<200 where !model.drafts.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(service.saved.map(\.info.id), [id])
    }

    func testALostAnswerToThrowingAwayIsToldAsThrownAway() async {
        let id = await read()
        service.losesAnswer = true
        await model.save(id)
        service.losesDeleteAnswer = true
        let isGone = await model.discard(id)
        XCTAssertFalse(isGone)
        await model.send()
        XCTAssertEqual(news, [.thrownAway], "Nobody else deleted it")
        XCTAssertTrue(model.drafts.isEmpty)
        XCTAssertTrue(service.saved.isEmpty)
    }

    func testSavedWhileItIsThrownAwayIsNotToldAsSaved() async {
        let id = await read()
        let gate = Gate()
        service.meanwhile = { await gate.wait() }
        var isTold = false
        model.onSaved = { _ in isTold = true }
        let saving = Task { await model.save(id) }
        await until { service.sent.count == 1 }
        let discarding = Task { await model.discard(id) }
        for _ in 0..<50 { await Task.yield() }
        gate.open()
        await saving.value
        _ = await discarding.value
        for _ in 0..<50 { await Task.yield() }
        XCTAssertFalse(isTold)
        XCTAssertEqual(service.deleted.map(\.id), [id])
        XCTAssertEqual(news, [])
    }

    func testThrowingAwayTheOpenOneClosesTheSheet() async {
        let id = await read()
        _ = await model.discard(id)
        XCTAssertFalse(model.isSheetShown)
        XCTAssertEqual(model.sheetContent, .nothing)
    }

    // MARK: Another date

    func testACorrectedDateAsksForThatDay() async {
        let milk = FakeReceiptService.line("Lapte"), tick = UUID(), day = Day("2026-10-20")!
        let id = await read(FakeReceiptService.draft([milk]))
        await model.findTicks(for: id)
        XCTAssertTrue(service.searches.isEmpty, "The reading knew")
        service.products["Lapte"] = [FoundProduct(id: milk.product!.id, name: "Lapte", allergens: [], packs: [], tickedID: tick)]
        model.change(id) { $0.date = day }
        await model.findTicks(for: id)
        XCTAssertEqual(service.searches.map(\.day), [day])
        XCTAssertEqual(model.draft(id)?.lines[0].tickedID, tick)
        await model.findTicks(for: id)
        XCTAssertEqual(service.searches.count, 1)
    }

    func testAnAnswerForADateThatChangedAgainIsDropped() async {
        let milk = FakeReceiptService.line("Lapte")
        let id = await read(FakeReceiptService.draft([milk]))
        service.products["Lapte"] = [FoundProduct(id: milk.product!.id, name: "Lapte", allergens: [], packs: [], tickedID: UUID())]
        model.change(id) { $0.date = Day("2026-10-20") }
        let gate = Gate()
        service.meanwhile = { await gate.wait() }
        let finding = Task { await model.findTicks(for: id) }
        await until { service.searches.count == 1 }
        model.change(id) { $0.date = Day("2026-10-21") }
        gate.open()
        await finding.value
        XCTAssertNil(model.draft(id)?.lines[0].tickedID)
        XCTAssertEqual(model.draft(id)?.needsTicks, true)
    }

    func testAFailedSearchIsAskedAgain() async {
        let id = await read(FakeReceiptService.draft([FakeReceiptService.line("Lapte")]))
        service.productsError = URLError(.timedOut)
        model.change(id) { $0.date = Day("2026-10-20") }
        await model.findTicks(for: id)
        XCTAssertEqual(model.draft(id)?.needsTicks, true)
    }

    // MARK: The saved ones

    func testAnOlderListDoesNotReplaceANewerOne() async {
        let old = FakeReceiptService.receipt(), new = FakeReceiptService.receipt()
        service.saved = [old]
        let gate = Gate()
        service.meanwhile = { await gate.wait() }
        let slow = Task { await model.load() }
        await until { service.pages.count == 1 }
        // Somebody else saved one meanwhile.
        service.saved = [new, old]
        await model.load()
        gate.open()
        await slow.value
        XCTAssertEqual(model.receipts.map(\.id), [new.info.id, old.info.id])
    }

    func testOneOlderThanThoseOnScreenHidesNone() async {
        let newest = FakeReceiptService.receipt(day: Day("2099-10-02")!), between = FakeReceiptService.receipt(day: Day("2099-10-01")!)
        service.saved = [newest]
        service.hasMore = true
        await model.load()
        let id = await read()
        await model.save(id)
        XCTAssertEqual(model.receipts.map(\.id), [newest.info.id], "Else the next page would start after it")
        service.saved.insert(between, at: 1)
        service.hasMore = false
        await model.loadMore()
        XCTAssertEqual(service.pages.last, newest.info.id)
        XCTAssertEqual(model.receipts.map(\.id), [newest.info.id, between.info.id, id])
    }

    func testAPageThatWasOnItsWayWhenOneWasSavedIsReadAgain() async {
        let newest = FakeReceiptService.receipt(day: Day("2099-10-02")!)
        service.saved = [newest]
        service.hasMore = true
        await model.load()
        let id = await read()
        let gate = Gate()
        service.meanwhile = { await gate.wait() }
        let loading = Task { await model.loadMore() }
        await until { service.pages.count == 2 }
        await model.save(id)
        service.hasMore = false
        gate.open()
        await loading.value
        XCTAssertEqual(model.receipts.map(\.id), [newest.info.id, id])
    }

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
