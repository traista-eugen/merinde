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
    private lazy var list = ShoppingListModel(service: fakeList, store: store, retryTime: .seconds(60))
    private lazy var phone = PhoneReset(
        auth: auth, household: HouseholdModel(service: FakeHouseholdService()), recipes: RecipesModel(service: FakeRecipeService()),
        pantry: PantryModel(service: FakePantryService()), plan: PlanModel(service: FakePlanService()), shoppingList: list, toasts: toasts)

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

    func testLeavingTheHouseholdErasesThem() async {
        await signedIn()
        phone.leftHousehold()
        XCTAssertNil(kept)
        XCTAssertNil(toasts.toast, "Its Undo is for the old household")
    }
}
