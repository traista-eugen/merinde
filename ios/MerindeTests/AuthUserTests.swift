import XCTest
@testable import Merinde

final class AuthUserTests: XCTestCase {
    func testInitialsAreTheFirstLetterUppercased() {
        XCTAssertEqual(AuthUser(id: UUID(), email: "ana@example.com").initials, "A")
        XCTAssertEqual(AuthUser(id: UUID(), email: "  șerban@example.ro").initials, "Ș")
    }

    func testNoEmailGivesAQuestionMark() {
        XCTAssertEqual(AuthUser(id: UUID(), email: nil).initials, "?")
        XCTAssertEqual(AuthUser(id: UUID(), email: "").initials, "?")
    }
}
