import XCTest
@testable import Merinde

/// What stays on the phone when someone's session ends. A mix-up would lose their ticks without a word, or keep them
/// for someone who chose to go.
@MainActor
final class PhoneResetTests: XCTestCase {
    private let ana = AuthUser(id: UUID(), email: nil)
    private let store = PhoneStore(folder: .temporaryDirectory.appending(path: "reset-\(UUID().uuidString)"))
    private let fakeAuth = FakeAuthService(), fakeList = FakeShoppingListService(), toasts = ToastCenter()
    private lazy var auth = AuthModel(service: fakeAuth)
    private let fakeGoal = FakeCalorieGoalService()
    private lazy var calories = CalorieGoalModel(service: fakeGoal)
    private lazy var kitchen = CookingModel(store: store)
    private let fakePhotos = FakePhotoService()
    private lazy var photos = PhotosModel(service: fakePhotos, store: store, retryTime: .seconds(60))
    private lazy var list = ShoppingListModel(service: fakeList, store: store, retryTime: .seconds(60))
    private let fakeReceipts = FakeReceiptService()
    private lazy var receipts = ReceiptsModel(service: fakeReceipts, store: store, settings: UserDefaults(suiteName: "reset-tests")!)
    private let prices = PricesModel(service: FakePriceService(), waitTime: .zero)
    private lazy var phone = PhoneReset(
        auth: auth, household: HouseholdModel(service: FakeHouseholdService()), recipes: RecipesModel(service: FakeRecipeService()),
        pantry: PantryModel(service: FakePantryService()), plan: PlanModel(service: FakePlanService()), shoppingList: list,
        calories: calories, kitchen: kitchen, receipts: receipts, photos: photos, prices: prices, toasts: toasts)

    private var kept: SavedList? { store.read(SavedList.self, from: "shopping-list.json") }

    /// Signed in, with a tick that couldn't be sent.
    private func signedIn() async {
        fakeAuth.states = [ana]
        await auth.listen()
        list.start(for: HouseholdInfo(id: UUID(), name: "A", members: [], currentUserID: ana.id))
        fakeList.saved = [ListItem(id: UUID(), productID: nil, name: "Lapte", quantity: nil, unit: nil)]
        await list.load()
        fakeList.tickError = URLError(.notConnectedToInternet)
        list.setTicked(fakeList.saved[0].id, true)
        await until { list.isWaiting }
        XCTAssertEqual(kept?.ticks.count, 1)
        toasts.show("Removed", actionTitle: "Undo") {}
    }

    override func tearDown() { store.erase("shopping-list.json") }

    func testASessionThatEndsByItselfKeepsTheTicks() async {
        await signedIn()
        fakeAuth.states = [nil]
        await auth.listen()
        phone.signedOut()
        XCTAssertEqual(kept?.ticks.count, 1)
        XCTAssertTrue(list.items.isEmpty, "But they don't show")
        XCTAssertNil(toasts.toast)
    }

    func testChoosingToSignOutErasesThem() async {
        await signedIn()
        auth.signOut()
        phone.signedOut()
        XCTAssertNil(kept)
        XCTAssertNil(toasts.toast)
    }

    /// Whether they chose to go or the session ended: the next person on this phone never sees it.
    func testTheCalorieGoalGoesWithThePersonAndNotWithTheHousehold() async {
        fakeGoal.saved = CalorieGoal(kcal: 2_000)
        await calories.load()
        phone.leftHousehold()
        XCTAssertEqual(calories.goal?.kcal, 2_000)
        phone.signedOut()
        XCTAssertNil(calories.goal)
        XCTAssertFalse(calories.isKnown)
    }

    func testLeavingTheHouseholdErasesThem() async {
        await signedIn()
        phone.leftHousehold()
        XCTAssertNil(kept)
        XCTAssertNil(toasts.toast, "Its Undo is for the old household")
    }

    /// Like the ticks: kept when the session ends by itself, gone when the person goes or leaves the household.
    func testPhotosThatWaitGoLikeTheTicks() async throws {
        let owner = PhotosModel.Owner(user: ana.id, household: UUID())
        func add() async throws {
            fakePhotos.sending = [URLError(.notConnectedToInternet)]
            photos.start(for: owner)
            try await photos.addCover(TestPicture.small, at: .recipe(UUID()), replaces: nil)
            await photos.waitForSending()
        }
        await signedIn()
        try await add()
        fakeAuth.states = [nil]
        await auth.listen()
        phone.signedOut()
        XCTAssertEqual(photos.unsent(of: ana.id), 1)
        phone.leftHousehold()
        XCTAssertEqual(photos.unsent(of: ana.id), 0)
        try await add()
        auth.signOut()
        phone.signedOut()
        XCTAssertEqual(photos.unsent(of: ana.id), 0)
    }

    private func cook() {
        kitchen.resume(for: CookingModel.Owner(user: ana.id, household: UUID()))
        kitchen.begin(Cooking(
            user: ana.id, household: kitchen.owner!.household, recipe: UUID(), variant: UUID(), version: UUID(), title: "Soup",
            content: FakeRecipeService.content, times: nil, servings: 2, now: Date()))
    }

    func testWhatIsBeingCookedGoesWithThePersonAndWithTheHousehold() {
        cook()
        phone.signedOut()
        XCTAssertNil(kitchen.cooking)
        XCTAssertNil(store.read(Cooking.self, from: "cooking.json"))
        cook()
        XCTAssertNotNil(store.read(Cooking.self, from: "cooking.json"))
        phone.leftHousehold()
        XCTAssertNil(kitchen.cooking)
        XCTAssertNil(store.read(Cooking.self, from: "cooking.json"))
    }

    /// Signed in, with a receipt that isn't saved yet.
    private func readReceipt() async {
        fakeAuth.states = [ana]
        await auth.listen()
        receipts.start(for: HouseholdInfo(id: UUID(), name: "A", members: [], currentUserID: ana.id))
        receipts.startScan()
        receipts.setPhotos([Data([1])])
        receipts.read()
        await receipts.wait()
        XCTAssertEqual(receipts.drafts.count, 1)
        XCTAssertTrue(keepsReceipt)
    }

    private var keepsReceipt: Bool { FileManager.default.fileExists(atPath: store.folder.appending(path: "receipts.json").path) }

    func testAReceiptWaitsWhenTheSessionEndsByItself() async {
        await readReceipt()
        fakeAuth.states = [nil]
        await auth.listen()
        phone.signedOut()
        XCTAssertTrue(receipts.drafts.isEmpty, "It doesn't show")
        XCTAssertTrue(keepsReceipt)
    }

    func testAReceiptGoesWithWhoSignsOutAndWithTheHousehold() async {
        await readReceipt()
        phone.leftHousehold()
        XCTAssertFalse(keepsReceipt)
        await readReceipt()
        auth.signOut()
        phone.signedOut()
        XCTAssertTrue(receipts.drafts.isEmpty)
        XCTAssertFalse(keepsReceipt)
    }

    func testWhatWasSpentGoesWithThePersonAndWithTheHousehold() async {
        for leave in [phone.signedOut, phone.leftHousehold] {
            await prices.load()
            await prices.loadList(for: [ListItem(id: UUID(), productID: nil, name: "Lapte", quantity: nil, unit: nil)])
            XCTAssertFalse(prices.spending.isEmpty)
            XCTAssertNotNil(prices.list)
            leave()
            XCTAssertEqual(prices.state, .loading)
            XCTAssertTrue(prices.spending.isEmpty)
            XCTAssertNil(prices.list)
        }
    }
}
