import XCTest
@testable import Merinde

final class AmountTests: XCTestCase {
    func testAmounts() {
        XCTAssertEqual(Amount.text(500, "g"), "500 g")
        XCTAssertEqual(Amount.text(1.5, "kg"), 1.5.formatted() + " kg")
        XCTAssertEqual(Amount.text(3, "pc"), "3")
        XCTAssertEqual(Amount.text(0.5, "tbsp"), "½ tbsp")
        XCTAssertEqual(Amount.text(1, "clove"), "1 clove")
        XCTAssertEqual(Amount.text(1.5, "clove"), "1½ cloves")
        XCTAssertEqual(Amount.text(2, "bunch"), "2 bunches")
        XCTAssertNil(Amount.text(nil, nil))
        XCTAssertEqual(Amount.text(2, "sachet"), "2 sachet", "A unit the app doesn't know is shown as it is")
    }

    func testMinutes() {
        XCTAssertEqual(Amount.minutes(50), "50 min")
        XCTAssertEqual(Amount.minutes(60), "1 h")
        XCTAssertEqual(Amount.minutes(70), "1 h 10 min")
    }
}

final class DayTests: XCTestCase {
    func testTheDayIsThePhonesNotUTCs() {
        var bucharest = Calendar(identifier: .gregorian)
        bucharest.timeZone = TimeZone(identifier: "Europe/Bucharest")!
        // 23:30 UTC on the 29th is already the 30th in Romania.
        let date = ISO8601DateFormatter().date(from: "2026-10-29T23:30:00Z")!
        XCTAssertEqual(Day(date, calendar: bucharest).iso, "2026-10-30")
    }

    func testCountingDaysAcrossTheClockChange() throws {
        let before = try XCTUnwrap(Day("2026-10-24"))
        XCTAssertEqual(try XCTUnwrap(Day("2026-10-27")).days(since: before), 3)
        XCTAssertEqual(before.adding(days: 8).iso, "2026-11-01")
        XCTAssertNil(Day("soon"))
        XCTAssertNil(Day("2026-13-01"))
    }
}

final class RecipeRequestTests: XCTestCase {
    func testWhatCanBeSubmitted() {
        XCTAssertFalse(RecipeRequest(text: "  ").canSubmit)
        XCTAssertTrue(RecipeRequest(text: "pie").canSubmit)
        XCTAssertFalse(RecipeRequest(text: String(repeating: "a", count: 501)).canSubmit)
        XCTAssertFalse(RecipeRequest(text: "pie", eaters: []).canSubmit)
    }

    func testWithoutAddsTheIngredientsAndStaysWithinTheLimit() {
        XCTAssertEqual(RecipeRequest(text: "trout").without(["almonds"]).text, "trout, without almonds")
        let long = RecipeRequest(text: String(repeating: "a", count: 500), servings: 6).without(["almonds"])
        XCTAssertEqual(long.text.count, 500)
        XCTAssertTrue(long.text.hasSuffix(", without almonds"))
        XCTAssertEqual(long.servings, 6)
    }
}
