import XCTest
@testable import Merinde

/// Scripted stand-in for the backend's shopping list.
final class FakeShoppingListService: ShoppingListService, @unchecked Sendable {
    var saved: [ListItem] = []
    var error: Error?
    var additions: [ListAddition] = []
    private(set) var added: [[NeededFood]] = []
    private(set) var undone: [[ListAddition]] = []

    func openItems() async throws -> [ListItem] {
        if let error { throw error }
        return saved
    }

    func add(_ foods: [NeededFood], household: UUID) async throws -> [ListAddition] {
        added.append(foods)
        if let error { throw error }
        return additions
    }

    func undo(_ additions: [ListAddition]) async throws { undone.append(additions) }
}

@MainActor
final class ShoppingListModelTests: XCTestCase {
    private let fake = FakeShoppingListService()
    private lazy var list = ShoppingListModel(service: fake)
    private let toasts = ToastCenter()
    private let salt = NeededFood(name: "Sare", productID: UUID())

    func testAddingShowsOnTheListAndOffersUndo() async {
        fake.additions = [ListAddition(id: UUID(), isNew: true, previousQuantity: nil)]
        fake.saved = [ListItem(id: UUID(), productID: salt.productID, name: "Sare", quantity: nil, unit: nil)]
        await list.add([salt], household: UUID(), toasts: toasts)
        XCTAssertEqual(fake.added, [[salt]])
        XCTAssertTrue(list.contains("Sare de mare", productID: salt.productID))
        XCTAssertTrue(list.contains("SARE", productID: nil))
        XCTAssertFalse(list.contains("Piper", productID: nil))
        XCTAssertEqual(toasts.toast?.actionTitle, String(localized: "Undo"))
        toasts.toast?.action()
        while fake.undone.isEmpty { await Task.yield() }
        XCTAssertEqual(fake.undone, [fake.additions])
    }

    func testWhatIsThereAlreadyIsNotAdded() async {
        await list.add([salt], household: UUID(), toasts: toasts)
        XCTAssertEqual(toasts.toast?.message, String(localized: "Already on the list"))
    }

    func testCoversWhatIsThereInTheSameAmount() async {
        fake.saved = [
            ListItem(id: UUID(), productID: nil, name: "Ouă", quantity: 6, unit: .pc),
            ListItem(id: UUID(), productID: nil, name: "Lapte", quantity: 1, unit: .l),
            ListItem(id: UUID(), productID: nil, name: "Orez", quantity: nil, unit: nil),
        ]
        await list.load()
        XCTAssertTrue(list.covers(NeededFood(name: "ou", quantity: 6, unit: .pc)))
        XCTAssertFalse(list.covers(NeededFood(name: "ou", quantity: 7, unit: .pc)))
        XCTAssertTrue(list.covers(NeededFood(name: "lapte", quantity: 900, unit: .ml)))
        XCTAssertTrue(list.covers(NeededFood(name: "orez", quantity: 2, unit: .kg)))
        XCTAssertFalse(list.covers(NeededFood(name: "unt")))
        // Sent by the name on the list, so the backend finds the row.
        await list.add([NeededFood(name: "ou", quantity: 7, unit: .pc)], household: UUID(), toasts: toasts)
        XCTAssertEqual(fake.added.last?.first?.name, "Ouă")
    }

    func testALongListGoesInParts() async {
        await list.add((0..<130).map { NeededFood(name: "Aliment \($0)") }, household: UUID(), toasts: toasts)
        XCTAssertEqual(fake.added.map(\.count), [60, 60, 10])
    }

    func testAFailureCanBeTriedAgain() async {
        fake.error = URLError(.timedOut)
        await list.add([salt], household: UUID(), toasts: toasts)
        XCTAssertEqual(toasts.toast?.actionTitle, String(localized: "Try again"))
    }
}
