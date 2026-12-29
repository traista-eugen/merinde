import XCTest
@testable import Merinde

/// Scripted stand-in for the backend's shopping list. It keeps ticks as the backend does: per item the last
/// change wins, by how long ago it was made.
final class FakeShoppingListService: ShoppingListService, @unchecked Sendable {
    var saved: [ListItem] = []
    var error: Error?
    var tickError: Error?
    var additions: [ListAddition] = []
    /// Called while an answer is on its way.
    var meanwhile: (() async -> Void)?
    private(set) var added: [[NeededFood]] = []
    private(set) var undone: [[ListAddition]] = []
    private(set) var ticked: [[ListTick]] = []
    private var changes: [ListItem.ID: Date] = [:]

    private func wait() async {
        let hook = meanwhile
        meanwhile = nil
        await hook?()
    }

    func items() async throws -> [ListItem] {
        if let error { throw error }
        let answer = saved
        await wait()
        return answer
    }

    /// Answers with one addition per food in place of `additions`.
    var addsEach = false
    /// Those, in order.
    private(set) var given: [ListAddition] = []
    /// Runs once, while the first part is being added.
    var whileAdding: (() async -> Void)?

    func add(_ foods: [NeededFood]) async throws -> [ListAddition] {
        try Self.check(foods.count)
        added.append(foods)
        let hook = whileAdding
        whileAdding = nil
        await hook?()
        if let error { throw error }
        if !addErrors.isEmpty, let error = addErrors.removeFirst() { throw error }
        guard addsEach else { return additions }
        let new = foods.map { _ in ListAddition(id: UUID(), isNew: true, previousQuantity: nil) }
        given += new
        return new
    }

    /// Runs once, while the first part is being taken back.
    var whileUndoing: (() async -> Void)?
    /// What `add` fails with, call by call.
    var addErrors: [Error?] = []
    /// What `undo` fails with, call by call.
    var undoErrors: [Error?] = []

    func undo(_ additions: [ListAddition]) async throws {
        try Self.check(additions.count)
        let hook = whileUndoing
        whileUndoing = nil
        await hook?()
        if !undoErrors.isEmpty, let error = undoErrors.removeFirst() { throw error }
        undone.append(additions)
    }

    /// The server takes no more in one request.
    private static func check(_ count: Int) throws {
        guard (1...60).contains(count) else { throw APIError.refused(.init(rawValue: "invalid_request")) }
    }

    /// Whose ticks the server can't use.
    var refused: Set<ListItem.ID> = []

    func tick(_ ticks: [ListTick]) async throws -> Set<ListItem.ID> {
        ticked.append(ticks)
        await wait()
        if let tickError { throw tickError }
        for tick in ticks where !refused.contains(tick.item) { receive(tick) }
        return refused
    }

    func receive(_ tick: ListTick) {
        guard tick.at >= changes[tick.item] ?? .distantPast, let index = saved.firstIndex(where: { $0.id == tick.item }) else { return }
        changes[tick.item] = tick.at
        saved[index].apply(tick)
    }

    func setAmount(_ id: ListItem.ID, quantity: Double?, unit: PantryUnit?) async throws {
        await wait()
        if let error { throw error }
        guard let index = saved.firstIndex(where: { $0.id == id }) else { return }
        (saved[index].quantity, saved[index].unit) = (quantity, unit)
    }

    func remove(_ id: ListItem.ID) async throws {
        await wait()
        if let error { throw error }
        saved.removeAll { $0.id == id }
    }

    private(set) var restored: [ListItem] = []

    func restore(_ item: ListItem) async throws {
        restored.append(item)
        if let error { throw error }
        saved.append(item)
    }
    func clear(_ ids: [ListItem.ID]) async throws { saved.removeAll { $0.isTicked && ids.contains($0.id) } }
}

@MainActor
final class ShoppingListModelTests: XCTestCase {
    private let fake = FakeShoppingListService()
    private lazy var list = ShoppingListModel(service: fake, retryTime: .seconds(60))
    private let toasts = ToastCenter()
    private let salt = NeededFood(name: "Sare", productID: UUID())
    private let home = HouseholdInfo(id: UUID(), name: "A", members: [], currentUserID: UUID())
    private let ioana = UUID()
    private let offlineError = URLError(.notConnectedToInternet)

    override func setUp() async throws { list.start(for: home) }

    private func item(_ name: String, _ category: String? = nil, _ quantity: Double? = nil, _ unit: PantryUnit? = nil) -> ListItem {
        ListItem(id: UUID(), productID: nil, name: name, quantity: quantity, unit: unit, category: category)
    }

    // MARK: Adding what is needed

    func testAddingShowsOnTheListAndOffersUndo() async {
        fake.additions = [ListAddition(id: UUID(), isNew: true, previousQuantity: nil)]
        fake.saved = [ListItem(id: UUID(), productID: salt.productID, name: "Sare", quantity: nil, unit: nil)]
        await list.add([salt], toasts: toasts)
        XCTAssertEqual(fake.added, [[salt]])
        XCTAssertTrue(list.contains("Sare de mare", productID: salt.productID))
        XCTAssertTrue(list.contains("SARE", productID: nil))
        XCTAssertFalse(list.contains("Piper", productID: nil))
        XCTAssertEqual(toasts.toast?.actionTitle, String(localized: "Undo"))
        toasts.toast?.action()
        await until { !fake.undone.isEmpty }
        XCTAssertEqual(fake.undone, [fake.additions])
    }

    func testWhatIsThereAlreadyIsNotAdded() async {
        await list.add([salt], toasts: toasts)
        XCTAssertEqual(toasts.toast?.message, String(localized: "Already on the list"))
    }

    func testCoversWhatIsThereInTheSameAmount() async {
        fake.saved = [item("Ouă", nil, 6, .pc), item("Lapte", nil, 1, .l), item("Orez")]
        await list.load()
        XCTAssertTrue(list.covers(NeededFood(name: "ou", quantity: 6, unit: .pc)))
        XCTAssertFalse(list.covers(NeededFood(name: "ou", quantity: 7, unit: .pc)))
        XCTAssertTrue(list.covers(NeededFood(name: "lapte", quantity: 900, unit: .ml)))
        XCTAssertTrue(list.covers(NeededFood(name: "orez", quantity: 2, unit: .kg)))
        XCTAssertFalse(list.covers(NeededFood(name: "unt")))
        // Sent by the name on the list, so the backend finds the row.
        await list.add([NeededFood(name: "ou", quantity: 7, unit: .pc)], toasts: toasts)
        XCTAssertEqual(fake.added.last?.first?.name, "Ouă")
    }

    func testATickedFoodIsNotCountedAsStillToBuy() async {
        fake.saved = [item("Orez")]
        fake.saved[0].isTicked = true
        await list.load()
        XCTAssertFalse(list.covers(NeededFood(name: "orez")))
    }

    func testALongListGoesInParts() async {
        await list.add((0..<130).map { NeededFood(name: "Aliment \($0)") }, toasts: toasts)
        XCTAssertEqual(fake.added.map(\.count), [60, 60, 10])
    }

    func testUndoGoesInPartsAndGoesOnWhereItFailed() async {
        fake.addsEach = true
        fake.undoErrors = [nil, URLError(.timedOut)]
        await list.add((0..<130).map { NeededFood(name: "Aliment \($0)") }, toasts: toasts)
        toasts.toast?.action()
        await until { toasts.toast?.actionTitle == String(localized: "Try again") }
        XCTAssertEqual(fake.undone.map(\.count), [60])
        toasts.toast?.action()
        await until { fake.undone.count == 3 }
        XCTAssertEqual(fake.undone.map(\.count), [60, 60, 10])
        XCTAssertEqual(fake.undone.joined().map(\.id), fake.given.reversed().map(\.id), "The last one first, as it may have raised an earlier one")
    }

    func testTryAgainWorksWhileTheListStillLoads() async {
        fake.addsEach = true
        fake.addErrors = [nil, URLError(.timedOut)]
        fake.whileAdding = { [fake, toasts] in
            // The next answer on its way is the list's, after the failure.
            fake.meanwhile = {
                XCTAssertEqual(toasts.toast?.actionTitle, String(localized: "Try again"))
                toasts.toast?.action()
                await until { fake.added.count == 4 }
            }
        }
        await list.add((0..<130).map { NeededFood(name: "Aliment \($0)") }, toasts: toasts)
        await until { toasts.toast?.actionTitle == String(localized: "Undo") }
        XCTAssertEqual(fake.added.map(\.count), [60, 60, 60, 10])
        XCTAssertFalse(list.isAdding)
    }

    func testUndoTakesBackWhatAnEarlierTryAdded() async {
        fake.addsEach = true
        fake.addErrors = [nil, URLError(.timedOut)]
        await list.add((0..<130).map { NeededFood(name: "Aliment \($0)") }, toasts: toasts)
        XCTAssertEqual(toasts.toast?.actionTitle, String(localized: "Try again"))
        toasts.toast?.action()
        await until { toasts.toast?.actionTitle == String(localized: "Undo") }
        XCTAssertEqual(fake.added.map(\.count), [60, 60, 60, 10], "Not what is there already")
        toasts.toast?.action()
        await until { fake.undone.joined().count == 130 }
        XCTAssertEqual(Set(fake.undone.joined().map(\.id)), Set(fake.given.map(\.id)))
    }

    func testTheRestIsntTakenBackAfterSigningOut() async {
        fake.addsEach = true
        await list.add((0..<130).map { NeededFood(name: "Aliment \($0)") }, toasts: toasts)
        fake.whileUndoing = { @MainActor [list] in list.reset() }
        await tapAndWait()
        XCTAssertEqual(fake.undone.map(\.count), [60], "The rest would be asked of the next person's household")
        XCTAssertEqual(list.state, .loading, "Nor is their list read")
    }

    /// Someone else has signed in on this phone.
    private func nextPerson() {
        list.pause()
        list.start(for: HouseholdInfo(id: UUID(), name: "B", members: [], currentUserID: ioana))
    }

    private func tapAndWait() async {
        toasts.toast?.action()
        for _ in 0..<200 { await Task.yield() }
    }

    func testNoToastForTheNextPerson() async {
        fake.saved = [item("Lapte")]
        await list.load()
        fake.meanwhile = { @MainActor [list] in list.reset() }
        await list.remove(fake.saved[0], toasts: toasts)
        XCTAssertNil(toasts.toast)
    }

    func testUndoOfARemovedItemIsOnlyForWhoRemovedIt() async {
        fake.saved = [item("Lapte")]
        await list.load()
        await list.remove(list.items[0], toasts: toasts)
        nextPerson()
        await tapAndWait()
        XCTAssertTrue(fake.restored.isEmpty, "It would go to their household")
    }

    func testTheButtonsOfAddingAreOnlyForWhoAdded() async {
        fake.addsEach = true
        await list.add([salt], toasts: toasts)
        let undo = toasts.toast
        fake.undoErrors = [URLError(.timedOut)]
        undo?.action()
        await until { toasts.toast != undo }
        // Try again, after "Couldn't undo".
        nextPerson()
        await tapAndWait()
        XCTAssertTrue(fake.undone.isEmpty)
        // Undo.
        undo?.action()
        for _ in 0..<200 { await Task.yield() }
        XCTAssertTrue(fake.undone.isEmpty)
        // Try again, after "Couldn't add to the list".
        fake.error = URLError(.timedOut)
        await list.add([salt], toasts: toasts)
        fake.error = nil
        let sent = fake.added.count
        nextPerson()
        await tapAndWait()
        XCTAssertEqual(fake.added.count, sent)
    }

    func testAFailureCanBeTriedAgain() async {
        fake.error = URLError(.timedOut)
        await list.add([salt], toasts: toasts)
        XCTAssertEqual(toasts.toast?.actionTitle, String(localized: "Try again"))
    }

    // MARK: Adding by hand

    func testASecondTapWhileAddingDoesNothing() async {
        fake.additions = [ListAddition(id: UUID(), isNew: true, previousQuantity: nil)]
        let (list, salt, toasts) = (list, salt, toasts)
        fake.meanwhile = {
            await MainActor.run { XCTAssertTrue(list.isAdding) }
            await list.add([salt], toasts: toasts)
        }
        await list.add([salt], toasts: toasts)
        XCTAssertEqual(fake.added.count, 1)
        XCTAssertEqual(toasts.toast?.actionTitle, String(localized: "Undo"))
        XCTAssertFalse(list.isAdding)
    }

    func testAddingThatEndsAfterSigningOutSaysNothing() async {
        fake.additions = [ListAddition(id: UUID(), isNew: true, previousQuantity: nil)]
        let list = list
        fake.meanwhile = { await list.reset() }
        await list.add([salt], toasts: toasts)
        XCTAssertNil(toasts.toast)
        XCTAssertFalse(list.isAdding)
    }

    func testTheRestOfManyFoodsIsntAddedAfterSigningOut() async {
        fake.addsEach = true
        let foods = (0..<130).map { NeededFood(name: "food \($0)") }
        fake.whileAdding = { @MainActor [list] in list.reset() }
        await list.add(foods, toasts: toasts)
        XCTAssertEqual(fake.added.map(\.count), [60], "It would go to the next person's household")
        XCTAssertNil(toasts.toast)
    }

    func testAsWrittenKeepsDecimalsTogether() {
        XCTAssertEqual(
            ListEntry(text: "1,5 kg cartofi, 2 ouă,3 mere; 0,25 l ulei\npâine").asWritten.map(\.name),
            ["1,5 kg cartofi", "2 ouă", "3 mere", "0,25 l ulei", "pâine"])
    }

    func testTypedItemsAreReadByThePantryParser() async {
        let reader = FakePantryService()
        let milk = UUID()
        reader.answer = .success([
            DraftItem(name: "lapte", amount: .quantity(2, .l), match: ProductMatch(id: milk, name: "Lapte", score: 1)),
            DraftItem(name: "smântână", amount: .level(.have), match: ProductMatch(id: UUID(), name: "Smântână 20%", score: 0.7)),
            DraftItem(action: .set, name: "ouă", amount: .quantity(2, .pc)),
        ])
        fake.additions = [ListAddition(id: UUID(), isNew: true, previousQuantity: nil)]
        list.add("  2 l lapte, smântână, mai sunt doar 2 ouă ", reader: reader, toasts: toasts)
        XCTAssertEqual(list.entries.map(\.text), ["2 l lapte, smântână, mai sunt doar 2 ouă"])
        await until { list.entries.isEmpty }
        // A name that is only close stays as typed, and what is left isn't what to buy.
        XCTAssertEqual(fake.added, [[
            NeededFood(name: "lapte", productID: milk, quantity: 2, unit: .l, isFood: true), NeededFood(name: "smântână", isFood: true),
            NeededFood(name: "ouă", isFood: true),
        ]])
        XCTAssertNil(toasts.toast)
    }

    func testWhatCantBeReadStaysAndCanBeAddedAsWritten() async {
        let reader = FakePantryService()
        reader.answer = .failure(AIFailure.unavailable)
        list.add("detergent, saci\npâine", reader: reader, toasts: toasts)
        await until { list.entries.first?.status == .failed(.unavailable) }
        XCTAssertTrue(fake.added.isEmpty)
        list.addAsWritten(list.entries[0], toasts: toasts)
        await until { list.entries.isEmpty }
        XCTAssertEqual(fake.added.first?.map(\.name), ["detergent", "saci", "pâine"])
    }

    // MARK: Showing

    func testSectionsFollowTheAisles() async {
        fake.saved = [
            item("Detergent", "non_food"), item("Făină", "dry_goods"), item("Ouă", "eggs"), item("Pui", "meat_fresh"), item("Pâine", "bread"),
            item("Mere", "fruit_fresh"), item("Ceva"), item("Lapte", "dairy_fresh", 2, .l),
        ]
        await list.load()
        XCTAssertEqual(list.aisles.map(\.aisle), [.produce, .dairy, .bakery, .meat, .staples, .other])
        XCTAssertEqual(list.aisles[1].items.map(\.name), ["Ouă", "Lapte"])
        XCTAssertEqual(list.aisles[5].items.map(\.name), ["Detergent", "Ceva"])
        XCTAssertTrue(list.text.hasPrefix("• Detergent\n"))
        XCTAssertTrue(list.text.hasSuffix("• Lapte 2 l"))
    }

    func testAFailedRefreshKeepsTheList() async {
        fake.error = URLError(.notConnectedToInternet)
        await list.load()
        guard case .failed = list.state else { return XCTFail("nothing to show yet") }
        fake.error = nil
        fake.saved = [item("Lapte")]
        await list.load()
        fake.error = URLError(.timedOut)
        await list.load()
        XCTAssertEqual(list.items.count, 1)
        XCTAssertEqual(list.state, .loaded)
        XCTAssertNotNil(list.errorMessage)
    }

    func testAnOlderAnswerDoesntReplaceANewerOne() async {
        let old = item("Lapte"), new = item("Ouă")
        fake.saved = [old]
        fake.meanwhile = { @MainActor [list, fake] in
            fake.saved = [old, new]
            await list.load()
        }
        await list.load()
        XCTAssertEqual(list.items, [old, new])
    }

    func testTheNextPersonDoesntWaitForTheLastOnesTicks() async {
        let first = Gate(), second = Gate()
        fake.saved = [item("Lapte")]
        await list.load()
        fake.meanwhile = { await first.wait() }
        list.setTicked(fake.saved[0].id, true)
        await until { fake.ticked.count == 1 }
        nextPerson()
        fake.saved = [item("Ouă"), item("Pâine")]
        let load = Task { await list.load() }
        await until { list.state == .loaded }
        guard list.state == .loaded else { return first.open() }
        await load.value
        // The old request ends while theirs is on its way: still one at a time.
        fake.meanwhile = { await second.wait() }
        list.setTicked(fake.saved[0].id, true)
        await until { fake.ticked.count == 2 }
        first.open()
        for _ in 0..<200 { await Task.yield() }
        list.setTicked(fake.saved[1].id, true)
        for _ in 0..<200 { await Task.yield() }
        XCTAssertEqual(fake.ticked.count, 2)
        second.open()
        await until { list.unsent.isEmpty }
        XCTAssertEqual(list.ticked.count, 2)
    }

    // MARK: Ticking

    func testATickShowsAtOnceAndIsSent() async {
        fake.saved = [item("Lapte"), item("Ouă")]
        await list.load()
        let milk = fake.saved[0].id
        list.setTicked(milk, true)
        XCTAssertEqual(list.open.map(\.name), ["Ouă"])
        XCTAssertEqual(list.ticked.map(\.tickedBy), [home.currentUserID])
        await until { list.unsent.isEmpty }
        XCTAssertEqual(fake.ticked.map { $0.map(\.item) }, [[milk]])
        XCTAssertEqual(list.ticked.map(\.name), ["Lapte"])
        list.setTicked(milk, false)
        await until { list.unsent.isEmpty }
        XCTAssertEqual(list.open.count, 2)
    }

    func testTicksThatCantBeSentAreSentWithTheNextLoad() async {
        fake.saved = [item("Lapte"), item("Ouă")]
        await list.load()
        fake.tickError = URLError(.notConnectedToInternet)
        list.setTicked(fake.saved[0].id, true)
        await until { fake.ticked.count == 1 }
        await list.waitForTicks()
        await list.load()
        XCTAssertEqual(list.ticked.map(\.name), ["Lapte"], "a refresh doesn't take it back")
        XCTAssertTrue(list.isWaiting)
        fake.tickError = nil
        await list.load()
        XCTAssertTrue(list.unsent.isEmpty)
        XCTAssertEqual(fake.saved.filter(\.isTicked).map(\.name), ["Lapte"])
    }

    func testATapWhileAnotherIsSentIsSentNext() async {
        fake.saved = [item("Lapte")]
        await list.load()
        let milk = fake.saved[0].id
        fake.meanwhile = { @MainActor [list] in list.setTicked(milk, false) }
        list.setTicked(milk, true)
        await until { list.unsent.isEmpty }
        XCTAssertEqual(fake.ticked.map { $0.map(\.isTicked) }, [[true], [false]])
        XCTAssertFalse(list.items[0].isTicked)
    }

    func testARefusedTickGoesBack() async {
        fake.saved = [item("Lapte"), item("Ouă")]
        await list.load()
        fake.refused = [fake.saved[0].id]
        for item in fake.saved { list.setTicked(item.id, true) }
        await until { list.unsent.isEmpty }
        XCTAssertEqual(list.items.map(\.isTicked), [false, true])
        XCTAssertNotNil(list.errorMessage)
    }

    func testManyTicksGoInParts() async {
        fake.saved = (0..<205).map { item("Aliment \($0)") }
        await list.load()
        for item in fake.saved { list.setTicked(item.id, true) }
        await until { list.unsent.isEmpty }
        XCTAssertEqual(fake.ticked.map(\.count), [200, 5])
        XCTAssertTrue(list.open.isEmpty)
    }

    func testThePantryIsReadAgainOnceTicksAreSaved() async {
        fake.saved = [item("Lapte")]
        await list.load()
        var reads = 0
        list.onTicksSaved = { reads += 1 }
        fake.tickError = offlineError
        list.setTicked(fake.saved[0].id, true)
        await until { list.isWaiting }
        XCTAssertEqual(reads, 0)
        fake.tickError = nil
        await list.load()
        await until { reads == 1 }
    }

    func testDoneShoppingWaitsForTheTicks() async {
        fake.saved = [item("Lapte"), item("Detergent", "non_food"), item("Ouă")]
        await list.load()
        fake.tickError = offlineError
        for item in fake.saved.prefix(2) { list.setTicked(item.id, true) }
        await until { list.isWaiting }
        let failed = await list.finishShopping()
        XCTAssertNil(failed)
        XCTAssertEqual(list.items.count, 3, "cleared now, the food would never reach the pantry")
        fake.tickError = nil
        let done = await list.finishShopping()
        XCTAssertEqual(done.map { Set($0.map(\.name)) }, ["Lapte", "Detergent"])
        XCTAssertEqual(done?.filter(\.isFood).map(\.name), ["Lapte"])
        XCTAssertEqual(list.items.map(\.name), ["Ouă"])
    }

    func testClearingKeepsWhatSomeoneUntickedMeanwhile() async {
        fake.saved = [item("Lapte"), item("Ouă"), item("Pâine")]
        for index in [0, 1] { fake.saved[index].isTicked = true }
        await list.load()
        fake.saved[1].isTicked = false
        await list.clearTicked()
        XCTAssertEqual(list.items.map(\.name), ["Ouă", "Pâine"])
    }

    // MARK: Offline

    private let store = PhoneStore(folder: .temporaryDirectory.appending(path: "list-\(UUID().uuidString)"))

    /// The app as it opens in a shop without signal, after the list was read at home.
    private func openedOffline() async -> ShoppingListModel {
        let atHome = ShoppingListModel(service: fake, store: store)
        atHome.start(for: home)
        await atHome.load()
        (fake.error, fake.tickError) = (offlineError, offlineError)
        let list = ShoppingListModel(service: fake, store: store, retryTime: .seconds(60))
        list.start(for: home)
        await list.load()
        return list
    }

    private func signalIsBack() { (fake.error, fake.tickError) = (nil, nil) }

    func testTheListOpensOfflineAndTicksSurviveARestart() async {
        fake.saved = [item("Lapte", "dairy_fresh", 2, .l), item("Ouă")]
        let list = await openedOffline()
        XCTAssertEqual(list.state, .loaded)
        XCTAssertNil(list.errorMessage)
        XCTAssertEqual(list.items, fake.saved)

        list.setTicked(fake.saved[0].id, true)
        await until { list.isWaiting }
        let again = ShoppingListModel(service: fake, store: store)
        again.start(for: home)
        XCTAssertEqual(again.ticked.map(\.name), ["Lapte"])
        signalIsBack()
        await again.load()
        XCTAssertTrue(again.unsent.isEmpty)
        XCTAssertEqual(fake.saved.map(\.isTicked), [true, false])
        XCTAssertEqual(store.read(SavedList.self, from: "shopping-list.json")?.ticks, [])
    }

    func testOfflineTickLosesToALaterUntick() async {
        fake.saved = [item("Lapte")]
        let list = await openedOffline(), milk = fake.saved[0].id
        list.setTicked(milk, true)
        await until { list.isWaiting }
        fake.receive(ListTick(item: milk, isTicked: true, at: Date().addingTimeInterval(5), by: ioana))
        fake.receive(ListTick(item: milk, isTicked: false, at: Date().addingTimeInterval(10), by: ioana))
        signalIsBack()
        await list.load()
        XCTAssertFalse(list.items[0].isTicked)
        XCTAssertTrue(list.unsent.isEmpty)
    }

    func testOfflineTickWinsOverAnEarlierUntick() async {
        fake.saved = [item("Lapte")]
        let list = await openedOffline(), milk = fake.saved[0].id
        fake.receive(ListTick(item: milk, isTicked: false, at: Date().addingTimeInterval(-10), by: ioana))
        list.setTicked(milk, true)
        await until { list.isWaiting }
        signalIsBack()
        await list.load()
        XCTAssertEqual(list.items[0].tickedBy, home.currentUserID)
    }

    func testOnlyTheLastTapPerItemIsSentAndTwiceDoesNoHarm() async {
        fake.saved = [item("Lapte"), item("Ouă")]
        let list = await openedOffline(), ids = fake.saved.map(\.id)
        for isTicked in [true, false, true] { list.setTicked(ids[0], isTicked) }
        list.setTicked(ids[1], true)
        await until { list.isWaiting }
        signalIsBack()
        await list.send()
        let sent = fake.ticked.last!
        XCTAssertEqual(sent.count, 2)
        // The answer got lost, so the phone sends them again.
        for tick in sent { fake.receive(tick) }
        XCTAssertEqual(fake.saved.map(\.isTicked), [true, true])
    }

    func testTicksAreTriedAgainByThemselves() async {
        fake.saved = [item("Lapte")]
        let list = ShoppingListModel(service: fake, retryTime: .milliseconds(20))
        list.start(for: home)
        await list.load()
        // The phone thinks it is online, but the signal is too weak.
        fake.tickError = URLError(.timedOut)
        list.setTicked(fake.saved[0].id, true)
        await until { list.isWaiting }
        fake.tickError = nil
        while !list.unsent.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(fake.saved[0].isTicked)
        XCTAssertFalse(list.isWaiting)
    }

    func testSigningOutErasesTheListAndSomeoneElseDoesntSeeIt() async {
        fake.saved = [item("Lapte")]
        let list = await openedOffline()
        let other = HouseholdInfo(id: home.id, name: "A", members: [], currentUserID: UUID())
        let theirs = ShoppingListModel(service: fake, store: store)
        theirs.start(for: other)
        XCTAssertTrue(theirs.items.isEmpty)
        XCTAssertEqual(theirs.state, .loading)
        list.reset()
        XCTAssertNil(store.read(SavedList.self, from: "shopping-list.json"))
    }

    func testTicksWaitForTheSamePersonWhenTheSessionEnds() async {
        let store = PhoneStore(folder: .temporaryDirectory.appending(path: "list-\(UUID().uuidString)"))
        defer { store.erase("shopping-list.json") }
        func phone() -> ShoppingListModel { ShoppingListModel(service: fake, store: store, retryTime: .seconds(60)) }
        let milk = item("Lapte")
        fake.saved = [milk]
        let first = phone()
        first.start(for: home)
        await first.load()
        // The server says 401, so this is no refusal.
        fake.tickError = APIError.signedOut
        first.setTicked(milk.id, true)
        await first.waitForTicks()
        first.pause()
        XCTAssertTrue(first.items.isEmpty, "Nothing shows while nobody is signed in")
        fake.tickError = nil
        // The app was closed in between.
        let again = phone()
        again.start(for: home)
        XCTAssertEqual(again.ticked.map(\.id), [milk.id])
        await again.load()
        XCTAssertEqual(fake.ticked.last?.map(\.item), [milk.id])
        XCTAssertTrue(again.unsent.isEmpty)
    }

    func testTicksNeverGoToSomeoneElse() async {
        let store = PhoneStore(folder: .temporaryDirectory.appending(path: "list-\(UUID().uuidString)"))
        defer { store.erase("shopping-list.json") }
        let list = ShoppingListModel(service: fake, store: store, retryTime: .seconds(60))
        let milk = item("Lapte")
        fake.saved = [milk]
        list.start(for: home)
        await list.load()
        fake.tickError = APIError.signedOut
        list.setTicked(milk.id, true)
        await list.waitForTicks()
        list.pause()
        let sent = fake.ticked.count
        fake.tickError = nil
        // The same household, another person.
        list.start(for: HouseholdInfo(id: home.id, name: "A", members: [], currentUserID: ioana))
        await list.load()
        XCTAssertEqual(fake.ticked.count, sent)
        XCTAssertTrue(list.unsent.isEmpty)
    }

    func testAnotherHouseholdStartsEmpty() async {
        fake.saved = [item("Lapte")]
        await list.load()
        list.start(for: HouseholdInfo(id: UUID(), name: "B", members: [], currentUserID: home.currentUserID))
        XCTAssertTrue(list.items.isEmpty)
    }

    // MARK: Others

    func testWhatOthersDoShowsAfterALiveEvent() async {
        fake.saved = [item("Lapte")]
        let list = ShoppingListModel(service: fake, markTime: .milliseconds(20))
        await list.load()
        XCTAssertTrue(list.justAdded.isEmpty, "nothing is new on the first load")

        var bananas = item("Banane", "fruit_fresh")
        bananas.addedBy = ioana
        fake.saved.append(bananas)
        fake.receive(ListTick(item: fake.saved[0].id, isTicked: true, at: Date(), by: ioana))
        let (stream, events) = AsyncStream<LiveEvent>.makeStream()
        events.yield(.changed(.list))
        events.finish()
        await FakeLiveUpdates(stream: stream).follow(gather: .zero) { _ in await list.load() }

        XCTAssertEqual(list.ticked.map(\.tickedBy), [ioana])
        XCTAssertEqual(list.open.map(\.addedBy), [ioana])
        XCTAssertEqual(list.justAdded, [bananas.id])
        while !list.justAdded.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func testTheOneWhoTickedFirstStays() async {
        fake.saved = [item("Lapte")]
        await list.load()
        fake.receive(ListTick(item: fake.saved[0].id, isTicked: true, at: Date().addingTimeInterval(-10), by: ioana))
        list.setTicked(list.items[0].id, true)
        await until { list.unsent.isEmpty }
        XCTAssertEqual(list.ticked.map(\.tickedBy), [ioana])
    }

    // MARK: Changing

    func testRemoveOffersUndo() async {
        fake.saved = [item("Lapte", nil, 2, .l), item("Ouă")]
        await list.load()
        await list.remove(list.items[0], toasts: toasts)
        XCTAssertEqual(list.items.map(\.name), ["Ouă"])
        toasts.toast?.action()
        await until { list.items.count == 2 }
        XCTAssertEqual(list.items[1].quantity, 2)
    }

    func testAChangeThatFailsGoesBack() async {
        fake.saved = [item("Lapte", nil, 2, .l)]
        await list.load()
        fake.error = URLError(.timedOut)
        await list.setAmount(list.items[0].id, quantity: nil, unit: nil)
        XCTAssertEqual(list.items[0].quantity, 2)
        XCTAssertNotNil(list.errorMessage)
    }

    func testAChangeThatFailsTakesBackOnlyItself() async {
        fake.saved = [item("Lapte", nil, 2, .l), item("Ouă")]
        await list.load()
        let (milk, eggs) = (list.items[0], list.items[1])
        // The eggs are ticked and saved while the change waits; then the signal goes, so the list can't be read again.
        func fail(_ change: () async -> Void) async {
            fake.meanwhile = { @MainActor [list, fake] in
                fake.error = URLError(.timedOut)
                list.setTicked(eggs.id, true)
                await until { list.unsent.isEmpty }
            }
            await change()
            XCTAssertEqual(list.items.map(\.name), ["Lapte", "Ouă"])
            XCTAssertEqual(list.items.map(\.quantity), [2, nil])
            XCTAssertEqual(list.items.map(\.isTicked), [false, true])
            fake.error = nil
            list.setTicked(eggs.id, false)
            await until { list.unsent.isEmpty }
        }
        await fail { await list.setAmount(milk.id, quantity: 3, unit: .l) }
        await fail { await list.remove(milk, toasts: toasts) }
    }

    func testAnAnswerAfterSigningOutIsDropped() async {
        fake.saved = [item("Lapte")]
        fake.meanwhile = { @MainActor [list] in list.reset() }
        await list.load()
        XCTAssertTrue(list.items.isEmpty)
        XCTAssertEqual(list.state, .loading)
    }

}

/// Events by hand.
private struct FakeLiveUpdates: LiveUpdates {
    let stream: AsyncStream<LiveEvent>
    func events() -> AsyncStream<LiveEvent> { stream }
}

@MainActor
final class LiveUpdatesTests: XCTestCase {
    func testConnectingReadsEverythingAndChangesCloseTogetherAreOne() async {
        let (stream, events) = AsyncStream<LiveEvent>.makeStream()
        var refreshed: [Set<LiveTable>] = []
        events.yield(.connected)
        let task = Task {
            await FakeLiveUpdates(stream: stream).follow(gather: .milliseconds(20)) { refreshed.append($0) }
        }
        while refreshed.isEmpty { await Task.yield() }
        for _ in 0..<5 { events.yield(.changed(.list)) }
        events.yield(.changed(.pantry))
        events.finish()
        await task.value
        XCTAssertEqual(refreshed, [Set(LiveTable.allCases), [.list, .pantry]])
    }

    func testAChangeDuringARefreshRefreshesAgain() async {
        let (stream, events) = AsyncStream<LiveEvent>.makeStream()
        var refreshed: [Set<LiveTable>] = []
        events.yield(.changed(.list))
        await FakeLiveUpdates(stream: stream).follow(gather: .zero) { tables in
            refreshed.append(tables)
            if refreshed.count == 1 {
                events.yield(.changed(.list))
                events.finish()
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        XCTAssertEqual(refreshed, [[.list], [.list]])
    }
}
