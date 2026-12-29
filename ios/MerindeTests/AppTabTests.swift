import XCTest
@testable import Merinde

final class AppTabTests: XCTestCase {
    /// Decision 0007: Plan, Recipes, List, Pantry, Spending.
    func testTabOrder() {
        XCTAssertEqual(AppTab.allCases, [.plan, .recipes, .list, .pantry, .spending])
    }

    func testSymbolsMatchTheDesign() {
        XCTAssertEqual(AppTab.allCases.map(\.systemImage),
                       ["calendar", "book.closed", "checklist", "refrigerator", "chart.bar"])
    }

    func testStoredTabSurvivesARelaunch() {
        for tab in AppTab.allCases {
            XCTAssertEqual(AppTab(rawValue: tab.rawValue), tab)
        }
        XCTAssertNil(AppTab(rawValue: "unknown"))
    }

    func testFirstLaunchOpensPlan() {
        XCTAssertEqual(AppTab.launchDefault, .plan)
    }
}
