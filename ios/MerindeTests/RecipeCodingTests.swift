import XCTest
@testable import Merinde

/// The shapes the server sends and expects ([addresses](../../docs/api.md#recipes)).
final class RecipeCodingTests: XCTestCase {
    func testChangeNotesAreShownInTheReadersLanguage() {
        XCTAssertEqual(ChangeNote.text("Written from \"a \"big\" pie\""), String(localized: "Written from “\("a \"big\" pie")”"))
        XCTAssertEqual(ChangeNote.text(ChangeNote.restored(2)), String(localized: "Restored version \(2)"))
        for other in ["Fără ouă", "Restored version of grandma's", "Written from \"", ""] {
            XCTAssertEqual(ChangeNote.text(other), other)
        }
    }

    func testPantrySummarySkipsWhatIsOutOrPastItsDateAndSortsWhatExpires() {
        let today = Day("2026-10-30")!
        func item(_ name: String, _ amount: PantryAmount, _ day: String?) -> PantryItem {
            PantryItem(id: UUID(), name: name, amount: amount, expiresOn: day.flatMap { Day($0) }, isEstimated: false)
        }
        let items = [
            item("dill", .level(.have), "2026-11-01"), item("spinach", .quantity(500, .g), "2026-10-30"), item("milk", .level(.out), "2026-10-30"),
            item("butter", .quantity(0, .g), "2026-10-30"), item("salt", .level(.have), nil), item("old yogurt", .quantity(1, .pc), "2026-10-29"),
        ]
        XCTAssertEqual(PantrySummary(of: items, today: today), PantrySummary(itemCount: 3, expiringSoon: ["spinach", "dill"]))
    }
}
